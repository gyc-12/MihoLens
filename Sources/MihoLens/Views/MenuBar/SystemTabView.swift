import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

private struct SettingsSelectionRowConfiguration<Option: Hashable> {
    let title: String
    let symbol: String
    let valueText: String
    let options: [Option]
    let optionTitle: (Option) -> String
    let isSelected: (Option) -> Bool
    let onSelect: (Option) -> Void
}

enum MaintenanceRowKind: CaseIterable {
    case flushFakeIPCache
    case flushDNSCache
    case updateGeoDatabase
    case openCoreDirectory

    var titleKey: String {
        switch self {
        case .flushFakeIPCache:
            "ui.action.flush_fakeip_cache"
        case .flushDNSCache:
            "ui.action.flush_dns_cache"
        case .updateGeoDatabase:
            "ui.action.update_geo_database"
        case .openCoreDirectory:
            "ui.action.open_core_directory"
        }
    }

    var symbol: String {
        switch self {
        case .flushFakeIPCache:
            "externaldrive.badge.minus"
        case .flushDNSCache:
            "network.badge.shield.half.filled"
        case .updateGeoDatabase:
            "arrow.down.circle"
        case .openCoreDirectory:
            "folder"
        }
    }

    var showsDivider: Bool {
        self != .openCoreDirectory
    }
}

struct MaintenanceActionRow<Trailing: View>: View {
    let title: String
    let symbol: String
    let tint: Color
    let isEnabled: Bool
    let showsDivider: Bool
    var configKey: String?
    var subtitle: String?
    let action: () -> Void
    @ViewBuilder let trailing: () -> Trailing

    @State private var isHovered = false

    var body: some View {
        Button(action: self.action) {
            HStack(spacing: T.space6) {
                IconBadge(symbol: self.symbol, tint: self.tint, size: 20)
                VStack(alignment: .leading, spacing: T.space2) {
                    Text(self.title)
                        .font(.app(size: T.FontSize.body, weight: .medium))
                        .foregroundStyle(nativePrimaryLabel)
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(.app(size: T.FontSize.caption))
                            .foregroundStyle(nativeSecondaryLabel)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let configKey {
                    SemanticTag(text: configKey, tint: nativeSecondaryLabel)
                }
                Spacer(minLength: T.space4)
                self.trailing()
            }
            .menuRowPadding(vertical: T.space6)
            .contentShape(Rectangle())
            .background(nativeHoverRowBackground(self.isEnabled && self.isHovered))
        }
        .buttonStyle(.plain)
        .disabled(!self.isEnabled)
        .opacity(self.isEnabled || self.subtitle != nil ? 1 : 0.62)
        .onHover { isHovered = self.isEnabled && $0 }
        .overlay(alignment: .bottom) {
            if self.showsDivider {
                Divider().opacity(0.4).padding(.leading, 30)
            }
        }
        .accessibilityLabel(self.title)
        .accessibilityHint(self.subtitle ?? "")
    }
}

struct MaintenancePillLabel: View {
    let text: String
    let tint: Color
    let symbol: String?
    let usesNeutralFill: Bool

    init(text: String, tint: Color, symbol: String? = nil, usesNeutralFill: Bool = false) {
        self.text = text
        self.tint = tint
        self.symbol = symbol
        self.usesNeutralFill = usesNeutralFill
    }

    var body: some View {
        HStack(spacing: T.space4) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.app(size: T.FontSize.caption, weight: .semibold))
            }
            Text(self.text)
        }
        .font(.app(size: T.FontSize.caption, weight: .medium))
        .foregroundStyle(self.tint)
        .lineLimit(1)
        .padding(.horizontal, T.space6)
        .padding(.vertical, T.space2)
        .background {
            Capsule(style: .continuous)
                .fill(self.usesNeutralFill ? nativeBadgeFill : self.tint.opacity(0.12))
        }
    }
}

private struct AppIconOptionButton: View {
    let variant: AppIconVariant
    let label: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: self.action) {
            ZStack {
                if let image = BrandIcon.image(for: self.variant) {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: 38, height: 38)
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(nativeBadgeFill)
                        .frame(width: 32, height: 32)
                }
            }
            .frame(width: 42, height: 42)
            .background {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(self.isSelected ? nativeAccent.opacity(0.12)
                        : (self.isHovered ? nativeHoverFill.opacity(0.08) : .clear))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        self.isSelected ? nativeAccent : (self.isHovered ? nativeControlBorder.opacity(0.6) : .clear),
                        lineWidth: self.isSelected ? 1.8 : 0.8)
            }
            .scaleEffect(self.isHovered && !self.isSelected ? 1.05 : 1.0)
            .animation(.easeOut(duration: 0.14), value: self.isHovered)
            .animation(.easeOut(duration: 0.14), value: self.isSelected)
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .suppressesFocusRing()
        .onHover { self.isHovered = $0 }
        .help(self.label)
        .accessibilityLabel(self.label)
        .accessibilityAddTraits(self.isSelected ? .isSelected : [])
    }
}

struct SystemTabView: TranslatingView {
    @Binding var scope: SettingsScope
    @State private var showsWebDAV = false
    @State private var showsAIAdvisor = false
    @State private var aiAdvisorConfigured = false
    @State private var aiAdvisorModel = ""
    @State private var snifferEditor: NativeSnifferSnapshot?
    enum ProxyCommandCopyTarget: Equatable {
        case local
        case currentEndpoint
    }

    @EnvironmentObject var appViewModel: AppViewModel
    @AppStorage("miholens.proxy.traffic.show_chart") private var showTrafficChart: Bool = false
    @State private var isExceptionsExpanded = false
    @State var isSecondaryPortsExpanded = false
    @FocusState var focusedPort: ProxyPortKind?
    @State private var copiedProxyCommandTarget: ProxyCommandCopyTarget?
    @State private var proxyCommandCopyResetTask: Task<Void, Never>?
    @State private var testURLDraft = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func settingsCardHeader(_ title: String, symbol: String, detail: String? = nil) -> some View {
        AppSectionHeader(title, symbol: symbol) {
            if let detail {
                Text(detail)
                    .font(.appMono(size: T.FontSize.micro, weight: .medium))
                    .foregroundStyle(self.nativeSecondaryLabel)
            }
        }
        .padding(.horizontal, T.space4)
        .padding(.bottom, T.space4)
    }

    func settingsRowLabel(symbol: String, title: String, tint: Color? = nil) -> some View {
        HStack(spacing: T.space6) {
            IconBadge(symbol: symbol, tint: tint ?? self.nativeInfo, size: 20)
            Text(title)
                .font(.app(size: T.FontSize.body, weight: .medium))
                .foregroundStyle(nativePrimaryLabel)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private func handleCopyProxyCommand(_ target: ProxyCommandCopyTarget, action: () -> Void) {
        action()

        self.proxyCommandCopyResetTask?.cancel()
        self.proxyCommandCopyResetTask = nil

        withAnimation(.snappy(duration: 0.16)) {
            self.copiedProxyCommandTarget = target
        }

        self.proxyCommandCopyResetTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 1_600_000_000)
            } catch {
                return
            }

            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.16)) {
                self.copiedProxyCommandTarget = nil
            }
            self.proxyCommandCopyResetTask = nil
        }
    }

    private func proxyCommandActionButton(
        title: String,
        target: ProxyCommandCopyTarget,
        helpTitle: String,
        helpDetail: String,
        action: @escaping () -> Void) -> some View
    {
        let copied = self.copiedProxyCommandTarget == target
        let foreground = copied
            ? self.nativePositive.opacity(T.Opacity.solid)
            : self.nativeSecondaryLabel
        let iconForeground = copied
            ? self.nativePositive.opacity(T.Opacity.solid)
            : self.nativeTertiaryLabel

        return Button {
            self.handleCopyProxyCommand(target) {
                action()
            }
        } label: {
            HStack(spacing: T.space4) {
                Text(title)
                    .font(.appMono(size: T.FontSize.caption, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .minimumScaleFactor(T.minimumScale)
                    .monospacedDigit()
                    .foregroundStyle(foreground)
                Image(systemName: copied ? "checkmark.circle.fill" : "doc.on.doc")
                    .font(.app(size: T.FontSize.caption, weight: .semibold))
                    .foregroundStyle(iconForeground)
            }
            .padding(.horizontal, T.space6)
            .padding(.vertical, T.space2)
            .background {
                Capsule(style: .continuous)
                    .fill(copied ? self.nativePositive.opacity(T.Opacity.tint) : self.nativeBadgeFill)
                    .overlay {
                        Capsule(style: .continuous)
                            .stroke(
                                copied
                                    ? self.nativePositive.opacity(0.18)
                                    : self.nativeControlBorder.opacity(0.42),
                                lineWidth: T.stroke)
                    }
            }
        }
        .buttonStyle(.plain)
        .help("\(helpTitle)\n\(helpDetail)")
    }

    private var configCard: some View {
        VStack(spacing: 0) {
            self.settingsCardHeader(
                self.tr("ui.section.config_file"),
                symbol: "doc.text",
                detail: self.appViewModel.isRemoteTarget ? nil : "YAML")
            HStack(spacing: T.space8) {
                self.settingsRowLabel(
                    symbol: "doc.text",
                    title: self.tr("ui.quick.switch_config"),
                    tint: self.nativePurple)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                if self.appViewModel.isRemoteTarget {
                    Text(self.tr("ui.machine.remote_readonly"))
                        .font(.app(size: T.FontSize.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    AttachedPopoverMenu(
                        width: ConfigSwitcherMenu.width,
                        opensOnHover: false,
                        onWillPresent: { self.appViewModel.refreshRemoteConfigMenuStates() },
                        label: { _ in
                            HStack(spacing: T.space2) {
                                Text(self.appViewModel.selectedConfigName)
                                    .foregroundStyle(nativeSecondaryLabel)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Image(systemName: "chevron.right")
                                    .font(.app(size: T.FontSize.caption, weight: .semibold))
                                    .foregroundStyle(nativeTertiaryLabel)
                            }
                            .font(.app(size: T.FontSize.caption, weight: .medium))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        },
                        content: { dismiss in
                            ConfigSwitcherMenu(dismiss: dismiss).environmentObject(self.appViewModel)
                        })
                    .frame(width: self.settingsMenuControlWidth, alignment: .trailing)
                    .appBorderedButtonStyle()
                    .controlSize(.small)
                    .disabled(self.appViewModel.isQuickRuleSaving)
                }
            }
            .menuRowPadding(vertical: T.space6)
        }
        .appSectionCard()
    }

    var terminalProxyRow: some View {
        let localTargetDisplay = self.appViewModel.localProxyCommandTargetDisplay()
        let managedTargetDisplay = self.appViewModel.managedEndpointProxyCommandTargetDisplay()
        let showManagedTargetAction = localTargetDisplay != managedTargetDisplay

        return HStack(spacing: T.space8) {
            self.settingsRowLabel(symbol: "terminal", title: self.tr("ui.quick.terminal"), tint: self.nativeWarning)
                .layoutPriority(1)
            Spacer(minLength: 0)
            HStack(spacing: T.space4) {
                self.proxyCommandActionButton(
                    title: self.appViewModel.localProxyCommandHostDisplay(),
                    target: .local,
                    helpTitle: self.tr("ui.quick.copy_terminal"),
                    helpDetail: localTargetDisplay)
                {
                    self.appViewModel.copyLocalProxyCommand()
                }
                if showManagedTargetAction {
                    self.proxyCommandActionButton(
                        title: self.appViewModel.managedEndpointProxyCommandHostDisplay(),
                        target: .currentEndpoint,
                        helpTitle: self.tr("ui.quick.copy_terminal_current_endpoint"),
                        helpDetail: managedTargetDisplay)
                    {
                        self.appViewModel.copyManagedEndpointProxyCommand()
                    }
                }
            }
        }
        .menuRowPadding(vertical: T.space6)
    }

    func settingsToggleRow(
        _ title: String,
        symbol: String,
        isOn: Binding<Bool>,
        configKey: String? = nil,
        isDisabled: Bool = false,
        showsDivider: Bool = true) -> some View
    {
        HStack(spacing: T.space8) {
            self.settingsRowLabel(symbol: symbol, title: title)
                .layoutPriority(1)
            if let configKey {
                SemanticTag(text: configKey, tint: self.nativeSecondaryLabel)
            }
            Spacer(minLength: 0)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(isDisabled)
        }
        .menuRowPadding(vertical: T.space6)
        .overlay(alignment: .bottom) {
            if showsDivider {
                Divider().opacity(0.4).padding(.leading, 30)
            }
        }
    }

    func settingsMenuRow(
        _ title: String,
        symbol: String,
        valueText: String,
        configKey: String? = nil,
        controlWidth: CGFloat? = nil,
        popoverWidth: CGFloat? = nil,
        showsDivider: Bool = true,
        @ViewBuilder options: @escaping (_ dismiss: @escaping () -> Void) -> some View) -> some View
    {
        let resolvedControlWidth = controlWidth ?? self.settingsMenuControlWidth

        return HStack(spacing: T.space8) {
            self.settingsRowLabel(symbol: symbol, title: title)
                .layoutPriority(1)
            if let configKey {
                SemanticTag(text: configKey, tint: self.nativeSecondaryLabel)
            }
            Spacer(minLength: 0)
            AttachedPopoverMenu(width: popoverWidth ?? resolvedControlWidth, opensOnHover: false) { _ in
                HStack(spacing: T.space2) {
                    Text(valueText)
                        .foregroundStyle(nativeSecondaryLabel)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.right")
                        .font(.app(size: T.FontSize.caption, weight: .semibold))
                        .foregroundStyle(nativeTertiaryLabel)
                }
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .frame(maxWidth: .infinity, alignment: .trailing)
            } content: { dismiss in
                options(dismiss)
            }
            .frame(width: resolvedControlWidth, alignment: .trailing)
            .appBorderedButtonStyle()
            .controlSize(.small)
        }
        .menuRowPadding(vertical: T.space6)
        .overlay(alignment: .bottom) {
            if showsDivider {
                Divider().opacity(0.4).padding(.leading, 30)
            }
        }
    }

    private func settingsSelectionRow(
        _ configuration: SettingsSelectionRowConfiguration<some Hashable>,
        configKey: String? = nil,
        showsDivider: Bool = true) -> some View
    {
        self.settingsMenuRow(
            configuration.title,
            symbol: configuration.symbol,
            valueText: configuration.valueText,
            configKey: configKey,
            controlWidth: configKey == nil ? nil : 96,
            showsDivider: showsDivider)
        { dismiss in
            ForEach(configuration.options, id: \.self) { option in
                AttachedPopoverMenuItem(
                    title: configuration.optionTitle(option),
                    selected: configuration.isSelected(option))
                {
                    configuration.onSelect(option)
                    dismiss()
                }
            }
        }
    }

    func systemProxyExceptionBinding(id: EditableSystemProxyException.ID) -> Binding<String> {
        Binding(
            get: {
                self.appViewModel.systemProxyExceptions.first(where: { $0.id == id })?.value ?? ""
            },
            set: { value in
                guard let index = self.appViewModel.systemProxyExceptions.firstIndex(where: { $0.id == id }) else {
                    return
                }
                self.appViewModel.systemProxyExceptions[index].value = value
            })
    }

    func systemProxyExceptionRow(_ exception: EditableSystemProxyException) -> some View {
        HStack(spacing: T.space4) {
            TextField(
                self.tr("ui.placeholder.system_proxy_exception"),
                text: self.systemProxyExceptionBinding(id: exception.id))
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .font(.appMono(size: T.FontSize.callout))
                .foregroundStyle(nativePrimaryLabel)

            Button {
                self.appViewModel.removeSystemProxyExceptionDraft(id: exception.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(nativeCritical.opacity(T.Opacity.solid))
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(self.tr("ui.action.remove_exception"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func settingsFeedbackBanner(text: String, color: Color, symbol: String) -> some View {
        SheetNote(text: text, tint: color, symbol: symbol).appSectionCard()
    }

    func statusBarModeLabel(_ mode: StatusBarDisplayMode) -> String {
        switch mode {
        case .iconAndSpeed:
            self.tr("ui.settings.display_mode.icon_and_speed")
        case .iconOnly:
            self.tr("ui.settings.display_mode.icon_only")
        case .speedOnly:
            self.tr("ui.settings.display_mode.speed_only")
        }
    }

    func appearanceModeLabel(_ mode: AppAppearanceMode) -> String {
        switch mode {
        case .system:
            self.tr("ui.settings.appearance.system")
        case .light:
            self.tr("ui.settings.appearance.light")
        case .dark:
            self.tr("ui.settings.appearance.dark")
        }
    }

    var settingsMenuControlWidth: CGFloat {
        let contentWidth = T.contentWidth - T.cardPadding * 2
        return min(152, max(118, contentWidth * 0.43))
    }

    var settingsPortFieldWidth: CGFloat {
        let contentWidth = T.contentWidth - T.cardPadding * 2
        return min(108, max(96, contentWidth * 0.30))
    }

    var maintenanceActionEnabled: Bool {
        SystemTabViewModel.maintenanceActionEnabled(session: self.appViewModel)
    }

    var geoUpdateActionEnabled: Bool {
        self.appViewModel.isRuntimeRunning && !self.appViewModel.isGeoUpdateInFlight
    }

    var geoUpdateFeedbackSymbol: String? {
        switch self.appViewModel.geoUpdateState {
        case .idle, .updating:
            nil
        case .succeeded:
            "checkmark.circle"
        case .failed:
            "exclamationmark.triangle"
        }
    }

    var geoUpdateFeedbackColor: Color {
        switch self.appViewModel.geoUpdateState {
        case .succeeded:
            nativePositive.opacity(T.Opacity.solid)
        case .failed:
            nativeCritical.opacity(T.Opacity.solid)
        default:
            nativeSecondaryLabel
        }
    }

    private var geoUpdatePill: some View {
        let state = SystemTabViewModel.geoUpdateActionState(for: self.appViewModel.geoUpdateState)

        return MaintenancePillLabel(
            text: self.tr(state.titleKey),
            tint: state.isFeedback ? self.geoUpdateFeedbackColor : self.nativeInfo,
            symbol: self.geoUpdateFeedbackSymbol)
    }

    private var geoUpdatingPill: some View {
        HStack(spacing: T.space4) {
            ProgressView()
                .controlSize(.mini)
            Text(self.tr("ui.action.geo_updating"))
        }
        .font(.app(size: T.FontSize.caption, weight: .medium))
        .foregroundStyle(self.nativeInfo)
        .padding(.horizontal, T.space6)
        .padding(.vertical, T.space2)
        .background(self.nativeInfo.opacity(0.12), in: Capsule(style: .continuous))
    }

    var isSystemProxyExceptionsSyncing: Bool {
        self.appViewModel.settingsSyncingKey == "system-proxy-exceptions"
    }

    var settingsFeedbackState: (message: String, color: Color, symbol: String)? {
        guard let feedback = SystemTabViewModel.feedbackState(session: appViewModel) else { return nil }
        let color: Color = switch feedback.kind {
        case .error:
            nativeCritical.opacity(T.Opacity.solid)
        case .warning:
            nativeWarning.opacity(T.Opacity.solid)
        case .success:
            nativePositive.opacity(T.Opacity.solid)
        }
        return (feedback.message, color, feedback.symbol)
    }

    func editableCoreSettingBinding(_ setting: AppViewModel.EditableCoreSetting) -> Binding<Bool> {
        Binding(
            get: { self.appViewModel.boolValue(for: setting) },
            set: { value in
                Task { await self.appViewModel.applyEditableCoreSetting(setting, to: value) }
            })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: T.sectionSpacing) {
            SettingsScopeHeader(scope: self.$scope)
            if let feedback = self.settingsFeedbackState {
                self.settingsFeedbackBanner(text: feedback.message, color: feedback.color, symbol: feedback.symbol)
            }
            switch self.scope {
            case .core:
                self.configCard
                self.coreParametersCard
                self.proxyPortsCard
                self.maintenanceCard
            case .app:
                self.appearanceCard
                self.behaviorCard
                self.integrationCard
                self.aiAdvisorCard
                self.backupCard
            }
        }
        .sheet(isPresented: $showsWebDAV) {
            WebDAVSyncSheetView(defaults: appViewModel.defaults).environmentObject(appViewModel)
        }
        .sheet(isPresented: $showsAIAdvisor) {
            AIAdvisorSettingsSheetView(
                defaults: appViewModel.defaults,
                resolveProxyEndpoint: { await appViewModel.resolveAIAdvisorProxyEndpoint() },
                onSaved: { self.refreshAIAdvisorStatus() })
                .environmentObject(appViewModel)
        }
        .sheet(item: $snifferEditor) { snapshot in
            SnifferSettingsSheetView(snapshot: snapshot).environmentObject(appViewModel)
        }
        .onAppear {
            self.testURLDraft = self.appViewModel.defaultHealthcheckURL
            self.refreshAIAdvisorStatus()
        }
        .onChange(of: self.appViewModel.customHealthcheckURL) { _ in
            self.testURLDraft = self.appViewModel.defaultHealthcheckURL
        }
        .onDisappear {
            self.proxyCommandCopyResetTask?.cancel()
            self.proxyCommandCopyResetTask = nil
        }
    }
}

// MARK: - Core settings

extension SystemTabView {
    private var coreParametersCard: some View {
        let isRemote = self.appViewModel.isRemoteTarget
        let coreToggleItems: [(id: String, title: String, symbol: String, isOn: Binding<Bool>)] = [
            (
                AppViewModel.EditableCoreSetting.allowLan.id,
                self.tr("ui.settings.allow_lan"),
                "network",
                self.editableCoreSettingBinding(.allowLan)),
            (
                AppViewModel.EditableCoreSetting.ipv6.id,
                self.tr("ui.settings.ipv6"),
                "globe",
                self.editableCoreSettingBinding(.ipv6)),
            (
                AppViewModel.EditableCoreSetting.tcpConcurrent.id,
                self.tr("ui.settings.tcp_concurrent"),
                "point.3.connected.trianglepath.dotted",
                self.editableCoreSettingBinding(.tcpConcurrent)),
        ]
        let selectedLogLevel = self.appViewModel.stringValue(for: .logLevel)

        return VStack(spacing: 0) {
            self.settingsCardHeader(
                self.tr("ui.section.core_parameters"),
                symbol: "gearshape.2",
                detail: isRemote ? "PATCH API" : "YAML + API")
            ForEach(coreToggleItems, id: \.id) { item in
                self.settingsToggleRow(
                    item.title,
                    symbol: item.symbol,
                    isOn: item.isOn,
                    configKey: item.id,
                    isDisabled: !self.appViewModel.canEditCoreFlags)
            }
            self.settingsSelectionRow(.init(
                title: self.tr("ui.settings.log_level"),
                symbol: "text.alignleft",
                valueText: selectedLogLevel,
                options: ConfigLogLevel.allCases,
                optionTitle: \.rawValue,
                isSelected: { selectedLogLevel.caseInsensitiveCompare($0.rawValue) == .orderedSame },
                onSelect: { level in
                    Task { await self.appViewModel.applyEditableCoreSetting(.logLevel, to: level.rawValue) }
                }),
                configKey: AppViewModel.EditableCoreSetting.logLevel.configKey,
                showsDivider: !isRemote)
                .disabled(!self.appViewModel.canEditCoreFlags)
            if !isRemote {
                self.nativeDNSIPv6Row
                MaintenanceActionRow(
                    title: tr("ui.settings.sniffer"),
                    symbol: "waveform.path.ecg",
                    tint: nativeInfo,
                    isEnabled: appViewModel.nativeSnifferSnapshot != nil && !appViewModel.isQuickRuleSaving,
                    showsDivider: false,
                    configKey: "sniffer")
                {
                    snifferEditor = appViewModel.nativeSnifferSnapshot
                } trailing: {
                    let enabled = appViewModel.nativeSnifferSnapshot?.settings.enable == true
                    SemanticTag(
                        text: tr(enabled ? "ui.sniffer.on" : "ui.sniffer.off"),
                        tint: enabled ? nativePositive : nativeSecondaryLabel)
                }
            }
        }
        .appSectionCard()
    }

    private var maintenanceCard: some View {
        let isRemote = self.appViewModel.isRemoteTarget
        return VStack(spacing: 0) {
            self.settingsCardHeader(
                self.tr("ui.section.maintenance"),
                symbol: "wrench.and.screwdriver")

            MaintenanceActionRow(
                title: self.tr(MaintenanceRowKind.flushFakeIPCache.titleKey),
                symbol: MaintenanceRowKind.flushFakeIPCache.symbol,
                tint: self.nativeWarning,
                isEnabled: self.maintenanceActionEnabled,
                showsDivider: MaintenanceRowKind.flushFakeIPCache.showsDivider)
            {
                Task { await self.appViewModel.flushFakeIPCache() }
            } trailing: {
                MaintenancePillLabel(
                    text: self.tr("ui.action.clean"),
                    tint: self.nativeSecondaryLabel,
                    usesNeutralFill: true)
            }

            MaintenanceActionRow(
                title: self.tr(MaintenanceRowKind.flushDNSCache.titleKey),
                symbol: MaintenanceRowKind.flushDNSCache.symbol,
                tint: self.nativeTeal,
                isEnabled: self.maintenanceActionEnabled,
                showsDivider: MaintenanceRowKind.flushDNSCache.showsDivider)
            {
                Task { await self.appViewModel.flushDNSCache() }
            } trailing: {
                MaintenancePillLabel(
                    text: self.tr("ui.action.clean"),
                    tint: self.nativeSecondaryLabel,
                    usesNeutralFill: true)
            }

            MaintenanceActionRow(
                title: self.tr(MaintenanceRowKind.updateGeoDatabase.titleKey),
                symbol: MaintenanceRowKind.updateGeoDatabase.symbol,
                tint: self.nativeInfo,
                isEnabled: self.geoUpdateActionEnabled,
                showsDivider: !isRemote)
            {
                Task { await self.appViewModel.upgradeGeo() }
            } trailing: {
                if self.appViewModel.isGeoUpdateInFlight {
                    self.geoUpdatingPill
                } else {
                    self.geoUpdatePill
                }
            }

            if !isRemote {
                MaintenanceActionRow(
                    title: self.tr(MaintenanceRowKind.openCoreDirectory.titleKey),
                    symbol: MaintenanceRowKind.openCoreDirectory.symbol,
                    tint: self.nativePurple,
                    isEnabled: true,
                    showsDivider: MaintenanceRowKind.openCoreDirectory.showsDivider)
                {
                    self.appViewModel.showCoreDirectoryInFinder()
                } trailing: {
                    HStack(spacing: T.space4) {
                        Text(self.tr("ui.common.finder"))
                        Image(systemName: "arrow.up.forward")
                    }
                    .font(.app(size: T.FontSize.caption, weight: .medium))
                    .foregroundStyle(self.nativeSecondaryLabel)
                    .lineLimit(1)
                }
            }
        }
        .appSectionCard()
    }

    private var nativeDNSIPv6Row: some View {
        let hasSnapshot = self.appViewModel.nativeDNSSnapshot != nil
        let isOn = Binding(
            get: { self.appViewModel.nativeDNSSnapshot?.dnsIPv6 ?? false },
            set: { value in Task { await self.appViewModel.applyNativeDNSIPv6(value) } })
        return VStack(alignment: .leading, spacing: T.space4) {
            HStack(spacing: T.space8) {
                self.settingsRowLabel(
                    symbol: "network.badge.shield.half.filled",
                    title: self.tr("ui.settings.dns_ipv6"))
                    .layoutPriority(1)
                SemanticTag(text: "dns.ipv6", tint: self.nativeSecondaryLabel)
                Spacer(minLength: 0)
                if self.appViewModel.isNativeDNSSaving {
                    ProgressView().controlSize(.mini)
                }
                Toggle(self.tr("ui.settings.dns_ipv6"), isOn: isOn)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!hasSnapshot || self.appViewModel.isNativeDNSSaving
                        || self.appViewModel.isQuickRuleSaving || self.appViewModel.isCoreSettingSyncing)
            }
            Text(self.tr("ui.settings.dns_ipv6_hint"))
                .font(.app(size: T.FontSize.caption))
                .foregroundStyle(self.nativeSecondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 26)
        }
        .menuRowPadding(vertical: T.space6)
        .overlay(alignment: .bottom) { Divider().opacity(0.4).padding(.leading, 30) }
    }
}

// MARK: - App settings

extension SystemTabView {
    private var appearanceCard: some View {
        VStack(spacing: 0) {
            self.settingsCardHeader(self.tr("ui.section.display"), symbol: "paintpalette")
            self.settingsSelectionRow(.init(
                title: self.tr("ui.settings.appearance"),
                symbol: "circle.lefthalf.filled",
                valueText: self.appearanceModeLabel(self.appViewModel.appearanceMode),
                options: AppAppearanceMode.allCases,
                optionTitle: self.appearanceModeLabel,
                isSelected: { self.appViewModel.appearanceMode == $0 },
                onSelect: self.appViewModel.setAppearanceMode))
            self.settingsSelectionRow(.init(
                title: self.tr("ui.settings.language"),
                symbol: "character.book.closed",
                valueText: self.appViewModel.uiLanguage == .zhHans ? self.tr("ui.language.zh_hans") : self
                    .tr("ui.language.en"),
                options: AppLanguage.allCases,
                optionTitle: { $0 == .zhHans ? self.tr("ui.language.zh_hans") : self.tr("ui.language.en") },
                isSelected: { self.appViewModel.uiLanguage == $0 },
                onSelect: self.appViewModel.setUILanguage))
            self.settingsSelectionRow(.init(
                title: self.tr("ui.settings.menu_bar_style"),
                symbol: "menubar.rectangle",
                valueText: self.statusBarModeLabel(self.appViewModel.statusBarDisplayMode),
                options: StatusBarDisplayMode.allCases,
                optionTitle: self.statusBarModeLabel,
                isSelected: { self.appViewModel.statusBarDisplayMode == $0 },
                onSelect: { self.appViewModel.statusBarDisplayMode = $0 }))
            self.settingsToggleRow(
                self.tr("ui.settings.show_traffic_chart"),
                symbol: "chart.xyaxis.line",
                isOn: self.$showTrafficChart)
            self.appIconPickerSection
        }
        .appSectionCard()
    }

    private var behaviorCard: some View {
        VStack(spacing: 0) {
            self.settingsCardHeader(self.tr("ui.section.panel_behavior"), symbol: "slider.horizontal.3")
            self.settingsToggleRow(
                self.tr("ui.traffic_stats.background"),
                symbol: "chart.bar.xaxis",
                isOn: self.$appViewModel.trafficStatisticsEnabled)
            self.settingsToggleRow(
                self.tr("ui.settings.auto_close_connections"),
                symbol: "arrow.triangle.2.circlepath",
                isOn: self.$appViewModel.autoCloseConnectionsOnSwitch)
                .help(self.tr("ui.settings.auto_close_connections.help"))
            self.defaultTestURLSection
        }
        .appSectionCard()
    }

    private var integrationCard: some View {
        VStack(spacing: 0) {
            self.settingsCardHeader(self.tr("ui.section.integration"), symbol: "macwindow")
            self.settingsToggleRow(
                self.tr("ui.settings.launch_at_login"),
                symbol: "person.crop.circle.badge.checkmark",
                isOn: Binding(get: { self.appViewModel.launchAtLoginEnabled },
                              set: { self.appViewModel.applyLaunchAtLogin($0) }))
            self.settingsToggleRow(
                self.tr("ui.settings.auto_start_core"),
                symbol: "power.circle",
                isOn: self.$appViewModel.autoStartCoreEnabled)
            self.settingsSelectionRow(.init(
                title: self.tr("ui.settings.quit_behavior"),
                symbol: "power",
                valueText: self.tr(self.appViewModel.quitBehavior.titleKey),
                options: QuitBehavior.allCases,
                optionTitle: { self.tr($0.titleKey) },
                isSelected: { self.appViewModel.quitBehavior == $0 },
                onSelect: { self.appViewModel.quitBehavior = $0 }))
            self.exceptionsSection
        }
        .appSectionCard()
        .animation(
            self.reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.80),
            value: self.isExceptionsExpanded)
    }

    @ViewBuilder
    private var exceptionsSection: some View {
        Button {
            self.isExceptionsExpanded.toggle()
        } label: {
            HStack(spacing: T.space8) {
                self.settingsRowLabel(
                    symbol: "arrowshape.turn.up.right.circle",
                    title: self.tr("ui.section.system_proxy_exceptions"))
                    .layoutPriority(1)
                Spacer(minLength: 0)
                HStack(spacing: T.space4) {
                    if self.appViewModel.hasPendingSystemProxyExceptionsChanges {
                        SemanticTag(
                            text: self.tr("ui.settings.unsaved"),
                            tint: self.nativeWarning,
                            monospaced: false)
                    }
                    let count = self.appViewModel.systemProxyExceptions.count
                    if count > 0 {
                        Text("\(count)")
                            .foregroundStyle(nativeSecondaryLabel)
                            .lineLimit(1)
                    }
                    Image(systemName: "chevron.right")
                        .font(.app(size: T.FontSize.caption, weight: .semibold))
                        .foregroundStyle(nativeTertiaryLabel)
                        .rotationEffect(.degrees(self.isExceptionsExpanded ? 90 : 0))
                }
                .font(.app(size: T.FontSize.caption, weight: .medium))
            }
            .menuRowPadding(vertical: T.space4)
        }
        .buttonStyle(.plain)

        if self.isExceptionsExpanded {
            VStack(alignment: .leading, spacing: T.space4) {
                Text(self.tr("ui.settings.system_proxy_exceptions_hint"))
                    .font(.app(size: T.FontSize.caption, weight: .regular))
                    .foregroundStyle(nativeSecondaryLabel)
                    .fixedSize(horizontal: false, vertical: true)

                if self.appViewModel.systemProxyExceptions.isEmpty {
                    Text(self.tr("ui.settings.system_proxy_exceptions_empty"))
                        .font(.app(size: T.FontSize.body, weight: .regular))
                        .foregroundStyle(nativeSecondaryLabel)
                } else {
                    VStack(alignment: .leading, spacing: T.space4) {
                        ForEach(self.appViewModel.systemProxyExceptions) { item in
                            self.systemProxyExceptionRow(item)
                        }
                    }
                }

                HStack(spacing: T.space4) {
                    TextField(
                        self.tr("ui.placeholder.system_proxy_exception"),
                        text: self.$appViewModel.systemProxyNewException)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .font(.app(size: T.FontSize.body, weight: .regular))
                        .foregroundStyle(nativePrimaryLabel)
                        .onSubmit {
                            self.appViewModel.addSystemProxyExceptionDraft()
                        }

                    Button(self.tr("ui.action.add_exception")) {
                        self.appViewModel.addSystemProxyExceptionDraft()
                    }
                    .appBorderedButtonStyle()
                    .controlSize(.small)
                    .disabled(!self.appViewModel.canAddSystemProxyException || self
                        .isSystemProxyExceptionsSyncing)
                }

                HStack(spacing: T.space4) {
                    Button {
                        self.appViewModel.restoreDefaultSystemProxyExceptionsDraft()
                    } label: {
                        Label(self.tr("ui.action.restore_defaults"), systemImage: "arrow.counterclockwise")
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .appBorderedButtonStyle()
                    .controlSize(.small)
                    .disabled(self.isSystemProxyExceptionsSyncing)

                    Button {
                        Task { await self.appViewModel.saveSystemProxyExceptions() }
                    } label: {
                        Label(self.tr("ui.action.save_exceptions"), systemImage: "checkmark.circle")
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .appBorderedButtonStyle(prominent: self.appViewModel.hasPendingSystemProxyExceptionsChanges)
                    .controlSize(.small)
                    .disabled(self.isSystemProxyExceptionsSyncing
                        || !self.appViewModel.hasPendingSystemProxyExceptionsChanges)
                }
            }
            .menuRowPadding(vertical: T.space4)
        }
    }

    private var backupCard: some View {
        let isRemote = self.appViewModel.isRemoteTarget
        return VStack(spacing: 0) {
            self.settingsCardHeader(self.tr("ui.section.backup"), symbol: "icloud")
            MaintenanceActionRow(
                title: self.tr("ui.dav.title"),
                symbol: "icloud.and.arrow.up",
                tint: self.nativeInfo,
                isEnabled: !isRemote && self.appViewModel.configService.configDirectory != nil,
                showsDivider: false,
                subtitle: self.tr(isRemote ? "ui.settings.backup_remote" : "ui.settings.backup_hint"))
            {
                self.showsWebDAV = true
            } trailing: {
                Image(systemName: "chevron.right").foregroundStyle(self.nativeSecondaryLabel)
            }
        }
        .appSectionCard()
    }

    private var aiAdvisorCard: some View {
        VStack(spacing: 0) {
            self.settingsCardHeader(self.tr("ui.section.ai_advisor"), symbol: "sparkles")
            MaintenanceActionRow(
                title: self.tr("ui.ai_advisor.entry_title"),
                symbol: "sparkles",
                tint: self.nativePurple,
                isEnabled: true,
                showsDivider: false,
                subtitle: self.tr(self.aiAdvisorConfigured
                    ? "ui.ai_advisor.entry_configured"
                    : "ui.ai_advisor.entry_unconfigured"))
            {
                self.showsAIAdvisor = true
            } trailing: {
                HStack(spacing: T.space6) {
                    if self.aiAdvisorConfigured, !self.aiAdvisorModel.isEmpty {
                        SemanticTag(text: self.aiAdvisorModel, tint: self.nativeAccent, monospaced: true)
                    } else {
                        SemanticTag(
                            text: self.tr("ui.ai_advisor.status_unconfigured"),
                            tint: self.nativeSecondaryLabel,
                            monospaced: false)
                    }
                    Image(systemName: "chevron.right").foregroundStyle(self.nativeSecondaryLabel)
                }
            }
        }
        .appSectionCard()
    }

    private func refreshAIAdvisorStatus() {
        let state = AIAdvisorSettings.configuredState(in: self.appViewModel.defaults)
        self.aiAdvisorConfigured = state.configured
        self.aiAdvisorModel = state.model
    }

    private var appIconPickerSection: some View {
        VStack(alignment: .leading, spacing: T.space6) {
            HStack(spacing: T.space8) {
                self.settingsRowLabel(symbol: "app.badge", title: self.tr("ui.settings.app_icon"))
                    .layoutPriority(1)
                Spacer(minLength: 0)
                Text(self.tr(self.appViewModel.appIconVariant.titleKey))
                    .font(.app(size: T.FontSize.caption, weight: .medium))
                    .foregroundStyle(self.nativeSecondaryLabel)
                    .lineLimit(1)
            }

            HStack(spacing: 0) {
                ForEach(AppIconVariant.allCases) { variant in
                    let selected = self.appViewModel.appIconVariant == variant
                    let label = self.tr(variant.titleKey)
                    AppIconOptionButton(
                        variant: variant,
                        label: label,
                        isSelected: selected)
                    {
                        self.appViewModel.setAppIconVariant(variant)
                    }
                    if variant != AppIconVariant.allCases.last {
                        Spacer(minLength: T.space4)
                    }
                }
            }
            .padding(.leading, 26)
        }
        .menuRowPadding(vertical: T.space6)
    }

    private var defaultTestURLSection: some View {
        let presets: [(label: String, url: String)] = [
            ("gstatic", AppViewModel.builtInHealthcheckURL),
            ("Cloudflare", AppViewModel.cloudflareHealthcheckURL),
        ]
        return VStack(alignment: .leading, spacing: T.space6) {
            self.settingsRowLabel(symbol: "speedometer", title: self.tr("ui.settings.test_url"))
            Text(self.tr("ui.settings.test_url_hint"))
                .font(.app(size: T.FontSize.caption))
                .foregroundStyle(self.nativeSecondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: T.space4) {
                TextField(AppViewModel.builtInHealthcheckURL, text: self.$testURLDraft)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .font(.appMono(size: T.FontSize.caption))
                    .foregroundStyle(self.nativePrimaryLabel)
                    .onSubmit { self.appViewModel.updateCustomHealthcheckURL(self.testURLDraft) }
                Button(self.tr("ui.proxy_provider.save")) {
                    self.appViewModel.updateCustomHealthcheckURL(self.testURLDraft)
                }
                .appBorderedButtonStyle()
                .controlSize(.small)
                .disabled(self.testURLDraft.trimmed == self.appViewModel.defaultHealthcheckURL)
            }
            HStack(spacing: T.space6) {
                ForEach(presets, id: \.url) { preset in
                    let selected = self.appViewModel.defaultHealthcheckURL == preset.url
                    Button {
                        self.testURLDraft = preset.url
                        self.appViewModel.updateCustomHealthcheckURL(preset.url)
                    } label: {
                        HStack(spacing: 3) {
                            if selected {
                                Image(systemName: "checkmark").font(.app(size: 9, weight: .bold))
                            }
                            Text(preset.label).font(.app(size: T.FontSize.caption, weight: .medium))
                        }
                        .padding(.horizontal, T.space6)
                        .padding(.vertical, T.space2)
                        .foregroundStyle(selected ? self.nativeAccent : self.nativeSecondaryLabel)
                        .background(
                            Capsule(style: .continuous)
                                .fill(selected ? self.nativeAccent.opacity(T.Opacity.tint) : self.nativeBadgeFill))
                    }
                    .buttonStyle(.plain)
                    .help(preset.url)
                }
                Spacer(minLength: 0)
            }
        }
        .menuRowPadding(vertical: T.space6)
    }
}
