import AppKit
import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct SeparatedForEach<Element: Equatable, ID: Hashable, RowContent: View>: View {
    private struct Item: Identifiable {
        let id: ID
        let element: Element
        let isLast: Bool
    }

    private let items: [Item]
    private let separator: Color
    private let content: (Element) -> RowContent

    init<Data: RandomAccessCollection>(
        data: Data,
        id idPath: KeyPath<Element, ID>,
        separator: Color,
        @ViewBuilder content: @escaping (Element) -> RowContent) where Data.Element == Element
    {
        let array = Array(data)
        self.items = array.enumerated().map { index, el in
            Item(id: el[keyPath: idPath], element: el, isLast: index == array.count - 1)
        }
        self.separator = separator
        self.content = content
    }

    var body: some View {
        ForEach(self.items) { item in
            self.content(item.element)
            if !item.isLast {
                Rectangle()
                    .fill(self.separator)
                    .frame(height: T.stroke)
            }
        }
    }
}

struct CompactSelectionMenuConfiguration<Option: Hashable & Identifiable> {
    let selection: Option
    let options: [Option]
    let symbol: String
    let helpText: String
    let optionTitle: (Option) -> String
    var selectionTitle: ((Option) -> String)? = nil
    let onSelect: (Option) -> Void
}

extension MenuBarRootView {
    var footerBar: some View {
        let mihomoRepositoryURL = URL(string: "https://github.com/MetaCubeX/mihomo")
        let mihomoSymbol = "cpu"

        return VStack(spacing: 0) {
            Divider().opacity(0.5)
            HStack(spacing: T.space6) {
                HStack(spacing: T.space6) {
                    self.footerInfo(
                        tr("ui.footer.core_mihomo", self.footerMihomoVersionText),
                        url: mihomoRepositoryURL,
                        iconSystemName: mihomoSymbol)

                    self.footerCoreUpgradeControl
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)

                self.footerVersionInfo
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.vertical, T.space8)
        }
    }

    var footerMihomoVersionText: String {
        let version = self.appViewModel.version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard version.first?.isNumber == true else { return version }
        return "v\(version)"
    }

    @ViewBuilder
    func footerInfo(_ text: String, url: URL?, iconSystemName: String? = nil) -> some View {
        if let url {
            Link(destination: url) {
                self.footerInfoLabel(text, iconSystemName: iconSystemName)
            }
            .buttonStyle(.plain)
        } else {
            self.footerInfoLabel(text, iconSystemName: iconSystemName)
        }
    }

    func footerInfoLabel(_ text: String, iconSystemName: String?) -> some View {
        HStack(spacing: T.space4) {
            if let iconSystemName {
                Image(systemName: iconSystemName)
                    .font(.app(size: T.FontSize.caption, weight: .semibold))
                    .foregroundStyle(self.nativeSecondaryLabel)
            }

            Text(text)
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(self.nativeSecondaryLabel)
                .lineLimit(1)
                .truncationMode(.middle)
                .minimumScaleFactor(T.minimumScale)
                .allowsTightening(true)
        }
        .help(text)
    }

    var footerCoreUpgradeControl: some View {
        self.compactAsyncIconButton(
            symbol: self.footerCoreUpgradeButtonSymbolName ?? "arrow.down.circle",
            label: self.footerCoreUpgradeButtonTitle,
            tint: self.footerCoreUpgradeButtonTint,
            baseTint: self.nativeSecondaryLabel,
            isLoading: self.appViewModel.isCoreUpgradeInFlight,
            size: 18,
            fontSize: T.FontSize.caption,
            hierarchicalSymbol: true)
        {
            await self.appViewModel.upgradeCore()
        }
        .disabled(!self.isFooterCoreUpgradeEnabled)
        .help(self.footerCoreUpgradeButtonHelp)
    }

    var isFooterCoreUpgradeEnabled: Bool {
        self.appViewModel.isRuntimeRunning && !self.appViewModel.isCoreUpgradeInFlight
    }

    var footerCoreUpgradeButtonTitle: String {
        switch self.appViewModel.coreUpgradeState {
        case .idle:
            tr("ui.action.upgrade_core")
        case .running:
            tr("ui.footer.core_upgrade.running")
        case .succeeded:
            tr("ui.footer.core_upgrade.success")
        case .alreadyLatest:
            tr("ui.footer.core_upgrade.latest")
        case .failed:
            tr("ui.footer.core_upgrade.failed")
        }
    }

    var footerCoreUpgradeButtonSymbolName: String? {
        switch self.appViewModel.coreUpgradeState {
        case .idle:
            "arrow.down.circle"
        case .running:
            nil
        case .succeeded:
            "checkmark.circle.fill"
        case .alreadyLatest:
            "checkmark.circle"
        case .failed:
            "exclamationmark.triangle.fill"
        }
    }

    var footerCoreUpgradeButtonTint: Color {
        switch self.appViewModel.coreUpgradeState {
        case .idle, .running:
            self.nativeAccent.opacity(T.Opacity.solid)
        case .succeeded, .alreadyLatest:
            self.nativePositive.opacity(T.Opacity.solid)
        case .failed:
            self.nativeCritical.opacity(T.Opacity.solid)
        }
    }

    var footerCoreUpgradeButtonHelp: String {
        if !self.appViewModel.isRuntimeRunning {
            return tr("ui.footer.core_upgrade.help.disabled")
        }

        switch self.appViewModel.coreUpgradeState {
        case .idle:
            return tr("ui.footer.core_upgrade.help")
        case .running:
            return tr("ui.footer.core_upgrade.help.running")
        case .succeeded:
            return tr("ui.footer.core_upgrade.help.success")
        case let .alreadyLatest(version):
            if let version, !version.isEmpty {
                return tr("ui.footer.core_upgrade.help.latest_version", version)
            }
            return tr("ui.footer.core_upgrade.help.latest")
        case let .failed(message):
            return tr("ui.footer.core_upgrade.help.failed", message)
        }
    }

    @ViewBuilder
    var footerVersionInfo: some View {
        if let update = self.appViewModel.availableAppUpdate {
            Link(destination: update.releaseURL) {
                self.footerVersionBadge(
                    text: tr("ui.footer.version", update.displayVersion),
                    symbol: "arrow.down.circle.fill",
                    tint: self.nativeAccent.opacity(T.Opacity.solid),
                    emphasized: true)
            }
            .buttonStyle(.plain)
            .help(tr("ui.footer.version_update_help", update.displayVersion))
            .accessibilityLabel(tr(
                "ui.footer.version_update_accessibility",
                self.appViewModel.currentAppVersionText,
                update.displayVersion))
        } else {
            if let releaseIndexURL = self.appViewModel.appReleaseIndexURL {
                Link(destination: releaseIndexURL) {
                    self.footerVersionBadge(
                        text: tr("ui.footer.version", self.appViewModel.currentAppVersionText),
                        symbol: nil,
                        tint: self.nativeSecondaryLabel,
                        emphasized: false)
                }
                .buttonStyle(.plain)
                .help(tr("ui.footer.version", self.appViewModel.currentAppVersionText))
            } else {
                self.footerVersionBadge(
                    text: tr("ui.footer.version", self.appViewModel.currentAppVersionText),
                    symbol: nil,
                    tint: self.nativeSecondaryLabel,
                    emphasized: false)
            }
        }
    }

    func footerVersionBadge(text: String, symbol: String?, tint: Color, emphasized: Bool) -> some View {
        HStack(spacing: T.space4) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.app(size: T.FontSize.caption, weight: .semibold))
            }

            Text(text)
                .font(.app(
                    size: T.FontSize.caption,
                    weight: emphasized ? .bold : .medium))
                .lineLimit(1)
                .minimumScaleFactor(T.minimumScale)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, T.space6)
        .padding(.vertical, T.space2)
    }
}

extension TranslatingView {
    /// Empty runtime data: explain what is missing and offer the one step that fixes it.
    func runtimeEmptyCard(symbol: String, title: String, message: String) -> some View {
        let model = self.appViewModel
        var detail = message
        var action: EmptyStateAction?
        if !model.isRuntimeRunning {
            if model.isRemoteTarget {
                detail = self.tr("ui.proxy.status.remote_unreachable")
            } else if model.configService.selectedConfig == nil {
                detail = self.tr("ui.empty.hint.no_config")
                action = EmptyStateAction(title: self.tr("ui.quick.import_local_config")) {
                    Task { await model.importLocalConfigFile() }
                }
            } else {
                detail = self.tr("ui.empty.hint.core_stopped")
                action = EmptyStateAction(title: self.tr("app.primary.start"), isDisabled: model.isCoreActionProcessing) {
                    Task { await model.startCore(trigger: .manual) }
                }
            }
        }
        return AppEmptyState(symbol: symbol, title: title, message: detail, action: action).appSectionCard()
    }

    var statusColor: Color {
        switch appViewModel.runtimeVisualStatus {
        case .runningHealthy: self.nativePositive.opacity(T.Opacity.solid)
        case .runningDegraded: self.nativeWarning.opacity(T.Opacity.solid)
        case .starting: self.nativeInfo.opacity(T.Opacity.solid)
        case .failed: self.nativeCritical.opacity(T.Opacity.solid)
        case .stopped: self.nativeSecondaryLabel
        }
    }

    func filterTextField(_ placeholder: String, text: Binding<String>) -> some View {
        self.filterTextField(placeholder, text: text, clearLabel: self.tr("ui.action.clear_search"))
    }

    func filterTextField(
        _ placeholder: String,
        text: Binding<String>,
        focus: FocusState<Bool>.Binding) -> some View
    {
        self.filterTextField(placeholder, text: text, focus: focus, clearLabel: self.tr("ui.action.clear_search"))
    }
}

extension View {
    var isDarkAppearance: Bool {
        // swiftlint:disable:next implicit_return
        NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    var nativeAccent: Color {
        Color(nsColor: .controlAccentColor)
    }

    var nativeInfo: Color {
        Color(nsColor: .systemBlue)
    }

    var nativePositive: Color {
        Color(nsColor: .systemGreen)
    }

    var nativeWarning: Color {
        Color(nsColor: .systemOrange)
    }

    var nativeCritical: Color {
        Color(nsColor: .systemRed)
    }

    var nativeTeal: Color {
        Color(nsColor: .systemTeal)
    }

    var nativeIndigo: Color {
        Color(nsColor: .systemIndigo)
    }

    var nativePurple: Color {
        Color(nsColor: .systemPurple)
    }

    var nativePrimaryLabel: Color {
        Color(nsColor: .labelColor)
    }

    var nativeBadgeFill: Color {
        Color(nsColor: .quaternaryLabelColor).opacity(T.Opacity.tint)
    }

    var nativeSelectedMenuText: Color {
        Color(nsColor: .selectedMenuItemTextColor)
    }

    var nativeShadow: Color {
        Color(nsColor: .shadowColor)
    }

    var nativeSecondaryLabel: Color {
        Color(nsColor: .secondaryLabelColor)
    }

    var nativeTertiaryLabel: Color {
        Color(nsColor: .tertiaryLabelColor)
    }

    var nativeSeparator: Color {
        Color(nsColor: .separatorColor)
    }

    var nativeControlFill: Color {
        Color(nsColor: .windowBackgroundColor)
    }

    var nativeControlBorder: Color {
        Color(nsColor: .separatorColor)
    }

    var nativeHoverFill: Color {
        Color(nsColor: .selectedContentBackgroundColor)
    }

    func nativeHoverRowBackground(
        _ hovered: Bool,
        cornerRadius: CGFloat = T.cornerRadius) -> some View
    {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(hovered ? self.nativeHoverFill.opacity(0.10) : .clear)
    }

    func nativeBadgeCapsule() -> some View {
        Capsule(style: .continuous).fill(self.nativeBadgeFill)
    }

    func filterChip(
        title: String,
        count: Int? = nil,
        selected: Bool,
        action: @escaping () -> Void) -> some View
    {
        Button(action: action) {
            HStack(spacing: T.space2) {
                Text(title)
                    .font(.app(size: T.FontSize.caption, weight: .medium))
                if let count {
                    Text("\(count)")
                        .font(.app(size: T.FontSize.caption, weight: selected ? .bold : .medium))
                        .foregroundStyle(selected ? self.nativeAccent.opacity(0.8) : self.nativeSecondaryLabel)
                }
            }
            .foregroundStyle(selected ? self.nativeAccent : self.nativeSecondaryLabel)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, T.space6)
            .padding(.vertical, T.space4)
            .background {
                if selected {
                    Capsule(style: .continuous).fill(self.nativeAccent.opacity(0.12))
                } else {
                    self.nativeBadgeCapsule()
                }
            }
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
    }

    func nativeRowFill(active: Bool, hovered: Bool) -> Color {
        if active {
            return self.nativeAccent.opacity(T.Opacity.selection)
        }
        if hovered {
            return self.nativeHoverFill
        }
        return self.nativeControlFill
    }

    func nativeActionBackground(hovered: Bool, destructive: Bool = false) -> Color {
        guard hovered else { return .clear }
        return destructive ? self.nativeCritical.opacity(T.Opacity.tint) : self.nativeHoverFill
    }

    func nativeActionForeground(hovered: Bool, destructive: Bool = false) -> Color {
        if destructive {
            return hovered ? self.nativeCritical : self.nativeSecondaryLabel
        }
        return hovered ? self.nativePrimaryLabel : self.nativeSecondaryLabel
    }

    func nativeControlSurface(cornerRadius: CGFloat = T.cornerRadius) -> some View {
        AppCardSurface(cornerRadius: cornerRadius)
    }

    func tabControlCard(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: T.space8) {
            content()
        }
        .appSectionCard(opaque: true)
    }

    func filterTextField(
        _ placeholder: String,
        text: Binding<String>,
        clearLabel: String? = nil) -> some View
    {
        self.filterTextFieldContainer(clearLabel: clearLabel, text: text) {
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .foregroundStyle(self.nativePrimaryLabel)
                .accessibilityLabel(placeholder)
        }
    }

    func filterTextField(
        _ placeholder: String,
        text: Binding<String>,
        focus: FocusState<Bool>.Binding,
        clearLabel: String? = nil) -> some View
    {
        self.filterTextFieldContainer(clearLabel: clearLabel, text: text) {
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .foregroundStyle(self.nativePrimaryLabel)
                .focused(focus)
                .accessibilityLabel(placeholder)
        }
    }

    private func filterTextFieldContainer(
        clearLabel: String?,
        text: Binding<String>,
        @ViewBuilder field: () -> some View) -> some View
    {
        HStack(spacing: T.space6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            field()
            if !text.wrappedValue.isEmpty {
                Button {
                    text.wrappedValue = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.app(size: T.FontSize.callout))
                        .foregroundStyle(self.nativeTertiaryLabel)
                }
                .buttonStyle(.plain)
                .help(clearLabel ?? "Clear")
                .accessibilityLabel(clearLabel ?? "Clear")
            }
        }
        .font(.app(size: T.FontSize.callout))
        .padding(T.space8)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: T.cornerRadius))
    }

    func emptyCard(_ text: String, symbol: String = "tray") -> some View {
        AppEmptyState(symbol: symbol, title: text).appSectionCard()
    }

    func emptyFilterCard(
        _ text: String,
        resetTitle: String,
        onReset: @escaping @MainActor () -> Void) -> some View
    {
        AppEmptyState(symbol: "line.3.horizontal.decrease.circle", title: text,
                      action: EmptyStateAction(title: resetTitle, prominent: false, handler: onReset))
            .appSectionCard()
    }

    func fractionSummaryBadge(current: Int, total: Int) -> some View {
        HStack(spacing: T.space1) {
            Text("\(current)")
                .font(.app(size: T.FontSize.caption, weight: .bold))
                .foregroundStyle(self.nativePrimaryLabel)
            Text("/")
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(self.nativeTertiaryLabel)
            Text("\(total)")
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(self.nativeSecondaryLabel)
        }
        .padding(.horizontal, T.space6)
        .padding(.vertical, T.space2)
        .background(self.nativeBadgeCapsule())
    }

    func compactIconButton(
        symbol: String,
        label: String,
        tint: Color,
        baseTint: Color? = nil,
        role: ButtonRole? = nil,
        size: CGFloat = 20,
        fontSize: CGFloat = T.FontSize.body,
        hierarchicalSymbol: Bool = false,
        isRevealed: Bool = true,
        action: @escaping () -> Void) -> some View
    {
        CompactAsyncIconButton(
            symbol: symbol,
            tint: tint,
            baseTint: baseTint ?? self.nativeSecondaryLabel,
            role: role,
            isLoading: false,
            size: size,
            fontSize: fontSize,
            hierarchicalSymbol: hierarchicalSymbol,
            isRevealed: isRevealed,
            syncAction: action)
            .accessibilityLabel(label)
            .help(label)
    }

    func compactIconMenu(
        symbol: String,
        label: String,
        tint: Color? = nil,
        baseTint: Color? = nil,
        size: CGFloat = T.compactRowHeight,
        fontSize: CGFloat = T.FontSize.callout,
        hierarchicalSymbol: Bool = false,
        items: [CompactMenuItem]) -> some View
    {
        CompactIconMenu(
            symbol: symbol,
            tint: tint ?? self.nativeInfo.opacity(T.Opacity.solid),
            baseTint: baseTint ?? self.nativeSecondaryLabel,
            size: size,
            fontSize: fontSize,
            hierarchicalSymbol: hierarchicalSymbol,
            items: items)
            .accessibilityLabel(label)
            .help(label)
    }

    func nativeContextMenu(_ itemsProvider: @escaping @MainActor () -> [CompactMenuItem]) -> some View {
        self.overlay { NativeContextMenuOverlay(itemsProvider: itemsProvider) }
    }

    func compactAsyncIconButton(
        symbol: String,
        label: String,
        tint: Color,
        baseTint: Color? = nil,
        role: ButtonRole? = nil,
        isLoading: Bool = false,
        size: CGFloat = 20,
        fontSize: CGFloat = T.FontSize.body,
        hierarchicalSymbol: Bool = false,
        isRevealed: Bool = true,
        action: @escaping () async -> Void) -> some View
    {
        CompactAsyncIconButton(
            symbol: symbol,
            tint: tint,
            baseTint: baseTint ?? self.nativeSecondaryLabel,
            role: role,
            isLoading: isLoading,
            size: size,
            fontSize: fontSize,
            hierarchicalSymbol: hierarchicalSymbol,
            isRevealed: isRevealed,
            action: action)
            .accessibilityLabel(label)
            .help(label)
    }

    func compactTopIcon(
        _ symbol: String,
        label: String,
        role: ButtonRole? = nil,
        warning: Bool = false,
        toneOverride: Color? = nil,
        isLoading: Bool = false,
        action: @escaping () async -> Void) -> some View
    {
        let tone: Color = if let toneOverride {
            toneOverride
        } else if warning {
            self.nativeCritical
        } else {
            self.nativeSecondaryLabel
        }

        return self.compactAsyncIconButton(
            symbol: symbol,
            label: label,
            tint: tone.opacity(T.Opacity.solid),
            role: role,
            isLoading: isLoading,
            size: T.compactRowHeight,
            fontSize: T.FontSize.callout,
            action: action)
    }

    func compactSelectionMenu(
        _ configuration: CompactSelectionMenuConfiguration<some Hashable & Identifiable>) -> some View
    {
        Menu {
            ForEach(configuration.options) { option in
                Button {
                    configuration.onSelect(option)
                } label: {
                    if configuration.selection == option {
                        Label(configuration.optionTitle(option), systemImage: "checkmark")
                    } else {
                        Text(configuration.optionTitle(option))
                    }
                }
            }
        } label: {
            Label((configuration.selectionTitle ?? configuration.optionTitle)(configuration.selection), systemImage: configuration.symbol)
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .lineLimit(1)
        }
        .appBorderedButtonStyle()
        .controlSize(.small)
        .help(configuration.helpText)
    }

    func compareLatency(lhs: Int?, rhs: Int?, ascending: Bool) -> ComparisonResult {
        let leftAvailable = self.isProxyNodeAvailable(lhs)
        let rightAvailable = self.isProxyNodeAvailable(rhs)
        if leftAvailable != rightAvailable {
            return leftAvailable ? .orderedAscending : .orderedDescending
        }
        guard leftAvailable, rightAvailable, let lhs, let rhs, lhs != rhs else {
            return .orderedSame
        }
        return (ascending ? lhs < rhs : lhs > rhs) ? .orderedAscending : .orderedDescending
    }

    func isProxyNodeAvailable(_ latency: Int?) -> Bool {
        guard let latency else { return false }
        return latency > 0
    }

    func latencyColor(_ value: Int?) -> Color {
        LatencyTier(value).color
    }

    func nextHovered<V: Equatable>(current: V?, target: V, isHovering: Bool) -> V? {
        isHovering ? target : (current == target ? nil : current)
    }

    func machineStatusTint(_ status: MachineConnectionStatus) -> Color {
        switch status {
        case .unknown:
            self.nativeSecondaryLabel
        case .checking:
            self.nativeWarning.opacity(T.Opacity.solid)
        case .connected:
            self.nativePositive.opacity(T.Opacity.solid)
        case .failed:
            self.nativeCritical.opacity(T.Opacity.solid)
        }
    }
}

struct CompactAsyncIconButton: View {
    private enum Action {
        case sync(() -> Void)
        case async(() async -> Void)
    }

    let symbol: String
    let tint: Color
    let baseTint: Color
    let role: ButtonRole?
    let isLoading: Bool
    let size: CGFloat
    let fontSize: CGFloat
    let hierarchicalSymbol: Bool
    var isRevealed = true
    private let action: Action

    @State private var hovered = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    init(
        symbol: String,
        tint: Color,
        baseTint: Color,
        role: ButtonRole?,
        isLoading: Bool,
        size: CGFloat,
        fontSize: CGFloat,
        hierarchicalSymbol: Bool,
        isRevealed: Bool = true,
        action: @escaping () async -> Void)
    {
        self.symbol = symbol
        self.tint = tint
        self.baseTint = baseTint
        self.role = role
        self.isLoading = isLoading
        self.size = size
        self.fontSize = fontSize
        self.hierarchicalSymbol = hierarchicalSymbol
        self.isRevealed = isRevealed
        self.action = .async(action)
    }

    init(
        symbol: String,
        tint: Color,
        baseTint: Color,
        role: ButtonRole?,
        isLoading: Bool,
        size: CGFloat,
        fontSize: CGFloat,
        hierarchicalSymbol: Bool,
        isRevealed: Bool = true,
        syncAction: @escaping () -> Void)
    {
        self.symbol = symbol
        self.tint = tint
        self.baseTint = baseTint
        self.role = role
        self.isLoading = isLoading
        self.size = size
        self.fontSize = fontSize
        self.hierarchicalSymbol = hierarchicalSymbol
        self.isRevealed = isRevealed
        self.action = .sync(syncAction)
    }

    var body: some View {
        let highlighted = self.isEnabled && (self.hovered || self.focused)

        Button(role: self.role) {
            switch self.action {
            case let .sync(handler):
                handler()
            case let .async(handler):
                Task { await handler() }
            }
        } label: {
            ZStack {
                Image(systemName: self.symbol)
                    .font(.app(size: self.fontSize, weight: .semibold))
                    .foregroundStyle(highlighted ? self.tint : self.baseTint)
                    .symbolRenderingMode(self.hierarchicalSymbol ? .hierarchical : .monochrome)
                    .opacity(self.isLoading ? 0 : 1)

                ProgressView()
                    .controlSize(.mini)
                    .opacity(self.isLoading ? 1 : 0)
            }
            .frame(width: self.size, height: self.size)
            .background(highlighted ? self.tint.opacity(0.12) : .clear,
                        in: RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(self.isLoading)
        .focused(self.$focused)
        .onHover { self.hovered = $0 }
        .opacity(self.isRevealed || highlighted || self.isLoading ? 1 : 0)
        .animation(self.reduceMotion ? nil : .easeOut(duration: 0.12), value: self.isRevealed || highlighted)
    }
}

enum CompactMenuRole: Equatable {
    case standard
    case destructive
}

enum CompactMenuItem {
    struct Action {
        let title: String
        let role: CompactMenuRole
        let isDisabled: Bool
        var symbol: String?
        var toolTip: String?
        let handler: @MainActor () -> Void
    }

    struct Toggle {
        let title: String
        let isOn: Bool
        let isDisabled: Bool
        let handler: @MainActor (Bool) -> Void
    }

    struct Submenu {
        let title: String
        let isDisabled: Bool
        let items: [CompactMenuItem]
    }

    case action(Action)
    case toggle(Toggle)
    case submenu(Submenu)
    case info(String)
    case separator

    static func action(
        _ title: String,
        role: CompactMenuRole = .standard,
        isDisabled: Bool = false,
        handler: @escaping @MainActor () -> Void) -> Self
    {
        .action(Action(title: title, role: role, isDisabled: isDisabled, handler: handler))
    }

    static func action(
        _ title: String,
        role: CompactMenuRole = .standard,
        isDisabled: Bool = false,
        symbol: String? = nil,
        toolTip: String? = nil,
        handler: @escaping @MainActor () -> Void) -> Self
    {
        .action(Action(
            title: title,
            role: role,
            isDisabled: isDisabled,
            symbol: symbol,
            toolTip: toolTip,
            handler: handler))
    }

    static func toggle(
        _ title: String,
        isOn: Bool,
        isDisabled: Bool = false,
        handler: @escaping @MainActor (Bool) -> Void) -> Self
    {
        .toggle(Toggle(title: title, isOn: isOn, isDisabled: isDisabled, handler: handler))
    }

    static func submenu(
        _ title: String,
        isDisabled: Bool = false,
        items: [CompactMenuItem]) -> Self
    {
        .submenu(Submenu(title: title, isDisabled: isDisabled, items: items))
    }
}

extension CompactMenuItem.Action {
    init(title: String, role: CompactMenuRole, isDisabled: Bool, handler: @escaping @MainActor () -> Void) {
        self.init(title: title, role: role, isDisabled: isDisabled, symbol: nil, toolTip: nil, handler: handler)
    }
}

@MainActor
private final class CompactMenuActionDispatcher: NSObject {
    private var handlers: [@MainActor () -> Void] = []

    func register(_ handler: @escaping @MainActor () -> Void) -> Int {
        self.handlers.append(handler)
        return self.handlers.count - 1
    }

    @objc func performAction(_ sender: NSMenuItem) {
        guard self.handlers.indices.contains(sender.tag) else { return }
        self.handlers[sender.tag]()
    }
}

@MainActor
final class CompactMenu {
    let menu: NSMenu
    private let dispatcher: CompactMenuActionDispatcher

    init(items: [CompactMenuItem]) {
        let dispatcher = CompactMenuActionDispatcher()
        self.dispatcher = dispatcher
        self.menu = Self.makeMenu(items: items, dispatcher: dispatcher)
    }

    func performAction(at index: Int) {
        guard self.menu.items.indices.contains(index) else { return }
        Self.performAction(for: self.menu.items[index])
    }

    static func performAction(for item: NSMenuItem) {
        guard item.isEnabled,
              let action = item.action,
              let target = item.target as? NSObject
        else {
            return
        }
        _ = target.perform(action, with: item)
    }

    @discardableResult
    func popUp(below anchor: NSView) -> Bool {
        guard anchor.window != nil else { return false }
        return self.menu.popUp(
            positioning: nil,
            at: Self.popupOrigin(for: anchor.bounds, isFlipped: anchor.isFlipped),
            in: anchor)
    }

    static func popupOrigin(for bounds: NSRect, isFlipped: Bool) -> NSPoint {
        if isFlipped {
            return NSPoint(x: bounds.minX, y: bounds.maxY + T.space4)
        }
        return NSPoint(x: bounds.minX, y: bounds.minY - T.space4)
    }

    private static func makeMenu(
        items: [CompactMenuItem],
        dispatcher: CompactMenuActionDispatcher) -> NSMenu
    {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            switch item {
            case let .action(action):
                let menuItem = NSMenuItem(
                    title: action.title,
                    action: #selector(CompactMenuActionDispatcher.performAction(_:)),
                    keyEquivalent: "")
                menuItem.target = dispatcher
                menuItem.tag = dispatcher.register(action.handler)
                menuItem.isEnabled = !action.isDisabled
                if let symbol = action.symbol {
                    menuItem.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                }
                menuItem.toolTip = action.toolTip
                if action.role == .destructive, !action.isDisabled {
                    menuItem.attributedTitle = NSAttributedString(
                        string: action.title,
                        attributes: [.foregroundColor: NSColor.systemRed])
                }
                menu.addItem(menuItem)
            case let .toggle(toggle):
                let menuItem = NSMenuItem(
                    title: toggle.title,
                    action: #selector(CompactMenuActionDispatcher.performAction(_:)),
                    keyEquivalent: "")
                menuItem.target = dispatcher
                menuItem.state = toggle.isOn ? .on : .off
                menuItem.isEnabled = !toggle.isDisabled
                menuItem.tag = dispatcher.register { [handler = toggle.handler, isOn = toggle.isOn] in
                    handler(!isOn)
                }
                menu.addItem(menuItem)
            case let .submenu(submenu):
                let menuItem = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
                menuItem.submenu = Self.makeMenu(items: submenu.items, dispatcher: dispatcher)
                menuItem.isEnabled = !submenu.isDisabled
                menu.addItem(menuItem)
            case let .info(title):
                let menuItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                menuItem.isEnabled = false
                menu.addItem(menuItem)
            case .separator:
                if let last = menu.items.last, !last.isSeparatorItem {
                    menu.addItem(.separator())
                }
            }
        }
        if let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
        return menu
    }
}

private struct NativeContextMenuOverlay: NSViewRepresentable {
    let itemsProvider: @MainActor () -> [CompactMenuItem]

    func makeNSView(context: Context) -> NativeContextMenuView {
        let view = NativeContextMenuView()
        view.itemsProvider = self.itemsProvider
        return view
    }

    func updateNSView(_ view: NativeContextMenuView, context: Context) {
        view.itemsProvider = self.itemsProvider
    }
}

final class NativeContextMenuView: NSView {
    @MainActor static var isTrackingContextMenu = false
    fileprivate var itemsProvider: @MainActor () -> [CompactMenuItem] = { [] }

    static func isContextClick(_ type: NSEvent.EventType, modifiers: NSEvent.ModifierFlags) -> Bool {
        type == .rightMouseDown || (type == .leftMouseDown && modifiers.contains(.control))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = self.window?.currentEvent,
              Self.isContextClick(event.type, modifiers: event.modifierFlags) else { return nil }
        return super.hitTest(point)
    }

    override func rightMouseDown(with event: NSEvent) {
        self.presentMenu(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        guard Self.isContextClick(event.type, modifiers: event.modifierFlags) else {
            super.mouseDown(with: event)
            return
        }
        self.presentMenu(with: event)
    }

    private func presentMenu(with event: NSEvent) {
        let compactMenu = CompactMenu(items: self.itemsProvider())
        guard compactMenu.menu.numberOfItems > 0 else { return }
        Self.isTrackingContextMenu = true
        defer { Self.isTrackingContextMenu = false }
        withExtendedLifetime(compactMenu) {
            NSMenu.popUpContextMenu(compactMenu.menu, with: event, for: self)
        }
    }
}

private final class CompactMenuAnchorBox {
    weak var view: NSView?
}

private struct CompactMenuAnchorView: NSViewRepresentable {
    let box: CompactMenuAnchorBox

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        self.box.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        self.box.view = nsView
    }
}

struct CompactIconMenu: View {
    let symbol: String
    let tint: Color
    let baseTint: Color
    let size: CGFloat
    let fontSize: CGFloat
    let hierarchicalSymbol: Bool
    let items: [CompactMenuItem]

    @State private var hovered = false
    @State private var anchorBox = CompactMenuAnchorBox()
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let highlighted = self.isEnabled && (self.hovered || self.focused)

        Button(action: self.presentMenu) {
            Image(systemName: self.symbol)
                .font(.app(size: self.fontSize, weight: .semibold))
                .foregroundStyle(highlighted ? self.tint : self.baseTint)
                .symbolRenderingMode(self.hierarchicalSymbol ? .hierarchical : .monochrome)
                .frame(width: self.size, height: self.size)
                .background(
                    highlighted ? self.tint.opacity(0.12) : .clear,
                    in: RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .focused(self.$focused)
        .frame(width: self.size, height: self.size)
        .contentShape(RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous))
        .onHover { self.hovered = $0 }
        .background(CompactMenuAnchorView(box: self.anchorBox).allowsHitTesting(false))
        .animation(self.reduceMotion ? nil : .easeOut(duration: 0.12), value: highlighted)
    }

    private func presentMenu() {
        guard self.isEnabled, let anchor = self.anchorBox.view else { return }
        let menu = CompactMenu(items: self.items)
        defer { self.hovered = false }
        _ = menu.popUp(below: anchor)
    }
}
