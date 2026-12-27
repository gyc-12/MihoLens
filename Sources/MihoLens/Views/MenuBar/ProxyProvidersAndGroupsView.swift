import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

extension CompactMenuItem {
    @MainActor
    static func proxyGroupDisplayOrder(model: AppViewModel) -> Self {
        .action(model.tr("ui.groups.reorder"), isDisabled: !model.canOrderProxyGroups, symbol: "arrow.up.arrow.down") {
            model.openProxyGroupOrderEditor()
        }
    }

    @MainActor
    static func groupVisibility(named name: String, model: AppViewModel) -> Self? {
        guard model.canEditNativeProxyGroup(name),
              let group = model.nativeProxyProviderDocument?.groups.first(where: { $0.name == name })
        else { return nil }
        let hidden = !group.hidden
        return .action(model.tr(hidden ? "ui.groups.hide" : "ui.groups.unhide"), symbol: hidden ? "eye.slash" : "eye") {
            Task { await model.setNativeProxyGroupHidden(name, hidden: hidden) }
        }
    }
}

extension ProxyTabView {
    var proxyProvidersSection: some View {
        let document = appViewModel.nativeProxyProviderDocument
        let entries = Dictionary(uniqueKeysWithValues: (document?.entries ?? []).map { ($0.name, $0) })
        let usingNative = appViewModel.canManageProxyProviders && document != nil
        let providers = usingNative ? (document?.entries.map(\.name) ?? []) : proxyStore.sortedProxyProviderNames
        let usingRuntime = !usingNative || appViewModel.nativeProvidersMatchRunningConfig

        return VStack(alignment: .leading, spacing: T.space6) {
            self.nodesSectionHeader(
                tr("ui.section.proxy_providers"),
                symbol: "externaldrive.fill",
                count: "\(providers.count)")
            {
                HStack(spacing: T.space2) {
                    if appViewModel.canManageProxyProviders {
                        self.compactIconButton(
                            symbol: "plus",
                            label: tr("ui.proxy_provider.add"),
                            tint: nativeInfo.opacity(T.Opacity.solid),
                            size: T.compactRowHeight,
                            fontSize: T.FontSize.callout)
                        {
                            appViewModel.openProxyProviderEditor(.add)
                        }
                        .disabled(!appViewModel.canStartProxyProviderEdit)
                    }
                    let label = tr(isProxyProvidersCollapsed ? "ui.action.expand" : "ui.action.collapse")
                    self.compactIconButton(
                        symbol: isProxyProvidersCollapsed ? "chevron.right" : "chevron.down",
                        label: label,
                        tint: nativePrimaryLabel,
                        size: T.compactRowHeight,
                        fontSize: T.FontSize.caption)
                    {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            isProxyProvidersCollapsed.toggle()
                        }
                    }
                }
            }

            if let message = appViewModel.nativeProxyProviderError ?? appViewModel.nativeProxyProviderNotice {
                SheetNote(text: message).padding(.horizontal, T.space4)
            }
            if providers.isEmpty && !isProxyProvidersCollapsed {
                SheetNote(text: tr("ui.empty.proxy_providers")).padding(.vertical, T.space8)
            } else if !isProxyProvidersCollapsed {
                VStack(spacing: T.space2) {
                    ForEach(providers, id: \.self) { name in
                        let entry = entries[name]
                        self.proxyProviderRow(name: name,
                            detail: usingRuntime && entry?.enabled != false ? proxyStore.proxyProvidersDetail[name] : nil,
                            entry: entry, usingRuntime: usingRuntime)
                    }
                }
            }
        }
        .appSectionCard()
    }

    func proxyProviderRow(name: String, detail: ProviderDetail?, entry: NativeProxyProvider?, usingRuntime: Bool) -> some View {
        let nodeCount = detail?.proxies?.count ?? 0
        let updatedText = ValueFormatter.relativeTime(from: detail?.updatedAt, language: language)
        let expireSeconds = detail?.subscriptionInfo?.expire
        let expireText = ValueFormatter.daysUntilExpiryShort(from: expireSeconds, language: language)
        let expireColor: Color = expireSeconds == 0 ? nativeSecondaryLabel : nativeWarning
        let upload = detail?.subscriptionInfo?.upload
        let download = detail?.subscriptionInfo?.download
        let total = detail?.subscriptionInfo?.total
        let usedRatio: Double? = {
            guard let total, total > 0, let upload, let download else { return nil }
            let used = upload + download
            return min(max(Double(used) / Double(total), 0), 1)
        }()
        let rowHorizontalPadding = T.space4
        let isUpdating = proxyStore.providerUpdating.contains(name)
        let hovered = hoveredProviderName == name
        let updateTimeWidth: CGFloat = 44

        let hasSubscription = detail?.subscriptionInfo != nil
        let status: String? = if entry?.enabled == false { tr("ui.proxy_provider.disabled") }
            else if entry != nil && !usingRuntime { tr(appViewModel.isRuntimeRunning ? "ui.proxy_provider.pending" : "ui.proxy_provider.stopped") }
            else if entry != nil && nodeCount == 0 { tr("ui.proxy_provider.unloaded") }
            else { nil }

        return VStack(alignment: .leading, spacing: T.space6) {
            HStack(alignment: .center, spacing: T.space6) {
                Image(systemName: "externaldrive.fill")
                    .font(.app(size: T.FontSize.caption, weight: .semibold))
                    .foregroundStyle(nativeTeal.opacity(T.Opacity.solid))
                    .frame(width: T.rowLeadingIcon, height: T.rowLeadingIcon)

                HStack(alignment: .center, spacing: T.space4) {
                    HStack(alignment: .center, spacing: T.space4) {
                        Text(name)
                            .font(.app(size: T.FontSize.body, weight: .semibold))
                            .foregroundStyle(nativePrimaryLabel)
                            .lineLimit(1)
                            .layoutPriority(1)

                        if let status {
                            SemanticTag(text: status, tint: entry?.enabled == false ? nativeSecondaryLabel : nativeWarning, monospaced: false)
                        } else {
                            SemanticTag(text: "\(nodeCount)", tint: nativeTeal).fixedSize()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if detail != nil {
                        Text(updatedText)
                            .font(.app(size: T.FontSize.caption, weight: .regular))
                            .foregroundStyle(nativeTertiaryLabel)
                            .lineLimit(1)
                            .frame(width: updateTimeWidth, alignment: .trailing)
                    }
                }
                .frame(maxWidth: .infinity)

                HStack(spacing: T.space2) {
                    if detail != nil {
                        self.providerActionButton(.refresh, isLoading: isUpdating, size: 22) {
                            await appViewModel.updateProxyProvider(name: name)
                        }
                        .disabled(appViewModel.isQuickRuleSaving || isUpdating)
                    }
                    if let entry {
                        let toggleLabel = tr(entry.enabled ? "ui.proxy_provider.disable" : "ui.proxy_provider.enable")
                        self.compactIconButton(
                            symbol: entry.enabled ? "pause.circle" : "play.circle",
                            label: toggleLabel,
                            tint: (entry.enabled ? nativeWarning : nativeTeal).opacity(T.Opacity.solid),
                            baseTint: entry.enabled ? nativeSecondaryLabel : nativeTeal,
                            size: 22,
                            fontSize: T.FontSize.callout)
                        {
                            appViewModel.openProxyProviderEditor(entry.enabled ? .disable : .enable, name: name)
                        }
                        .disabled(!appViewModel.canStartProxyProviderEdit)
                    }

                    let providerMenuItems = self.proxyProviderMenuItems(name: name, detail: detail, entry: entry)
                    let canOpenProviderMenu = (detail != nil && nodeCount > 0) || appViewModel.canStartProxyProviderEdit
                    if !providerMenuItems.isEmpty {
                        self.compactIconMenu(
                            symbol: "ellipsis.circle",
                            label: tr("ui.proxy_provider.manage"),
                            tint: nativeInfo.opacity(T.Opacity.solid),
                            size: 22,
                            fontSize: T.FontSize.callout,
                            items: providerMenuItems)
                            .disabled(!canOpenProviderMenu)
                    }
                }
            }

            if hasSubscription {
                VStack(alignment: .leading, spacing: T.space2) {
                    HStack(spacing: 0) {
                        Text(expireText)
                            .font(.app(size: T.FontSize.caption, weight: .regular))
                            .foregroundStyle(expireColor)
                        Spacer(minLength: T.space4)
                        if let upload, let download, let total {
                            let used = upload + download
                            let quotaText =
                                "\(ValueFormatter.bytesCompactNoSpace(used)) / " +
                                "\(ValueFormatter.bytesCompactNoSpace(total))"
                            Text(quotaText)
                                .font(.appMono(size: T.FontSize.caption))
                                .foregroundStyle(nativeSecondaryLabel)
                                .lineLimit(1)
                        }
                    }

                    if let usedRatio {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.065))
                                Capsule()
                                    .fill((usedRatio >= 0.9 ? nativeCritical : usedRatio >= 0.75 ? nativeWarning :
                                            nativeAccent).opacity(T.Opacity.solid))
                                    .frame(width: geo.size.width * usedRatio)
                            }
                        }
                        .frame(height: T.space4)
                    }
                }
                .padding(.leading, T.rowLeadingIcon + T.space6)
                .padding(.trailing, T.space2)
            }
        }
        .padding(.horizontal, rowHorizontalPadding)
        .padding(.vertical, T.space6)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous))
        .background(nativeHoverRowBackground(hovered))
        .nativeContextMenu {
            self.proxyProviderMenuItems(name: name, detail: detail, entry: entry)
        }
        .onHover { hoveredProviderName = self.nextHovered(
            current: hoveredProviderName,
            target: name,
            isHovering: $0) }
    }

    func proxyProviderMenuItems(name: String, detail: ProviderDetail?, entry: NativeProxyProvider?) -> [CompactMenuItem] {
        let model = self.appViewModel
        let hasNodes = !(detail?.proxies ?? []).isEmpty
        var items: [CompactMenuItem] = []

        if hasNodes {
            items.append(.action(tr("ui.batch_unlock.menu_action"), symbol: "sparkles") {
                model.networkCheckContext = .batch(.provider(name))
            })
            items.append(.action(tr("ui.batch_ip_quality.menu_action"), symbol: "checkmark.shield") {
                model.networkCheckContext = .ipQuality(.provider(name))
            })
        }

        if entry != nil {
            if !items.isEmpty {
                items.append(.separator)
            }
            let editDisabled = !model.canStartProxyProviderEdit
            items.append(.action(tr("ui.proxy_provider.edit"), isDisabled: editDisabled, symbol: "pencil") {
                model.openProxyProviderEditor(.edit, name: name)
            })
            items.append(.action(tr("ui.proxy_provider.delete"), role: .destructive, isDisabled: editDisabled, symbol: "trash") {
                model.openProxyProviderEditor(.delete, name: name)
            })
        }

        return items
    }

    enum ProviderAction {
        case healthcheck
        case refresh

        var symbol: String {
            switch self {
            case .healthcheck: "gauge.with.dots.needle.50percent"
            case .refresh: "arrow.triangle.2.circlepath"
            }
        }

        var labelKey: String {
            switch self {
            case .healthcheck: "ui.action.test_latency"
            case .refresh: "ui.action.refresh"
            }
        }
    }

    func providerActionButton(
        _ kind: ProviderAction,
        isLoading: Bool = false,
        size: CGFloat = T.compactRowHeight,
        action: @escaping () async -> Void) -> some View
    {
        let tone = kind == .healthcheck ? nativeTeal : nativeInfo
        return self.compactAsyncIconButton(
            symbol: kind.symbol,
            label: tr(kind.labelKey),
            tint: tone.opacity(T.Opacity.solid),
            isLoading: isLoading,
            size: size,
            fontSize: size <= T.rowLeadingIcon ? T.FontSize.caption : T.FontSize.callout,
            hierarchicalSymbol: true,
            action: action)
    }

    var proxyGroupMenuItems: [CompactMenuItem] {
        var items: [CompactMenuItem] = [
            .toggle(tr("ui.groups.fold"), isOn: appViewModel.foldTimeoutNodes) { isOn in
                appViewModel.foldTimeoutNodes = isOn
            },
            .proxyGroupDisplayOrder(model: self.appViewModel),
        ]

        guard appViewModel.canManageProxyProviders,
              let document = appViewModel.nativeProxyProviderDocument
        else {
            return items
        }

        items.append(.action(
            tr("ui.groups.create"),
            isDisabled: !appViewModel.canStartProxyProviderEdit)
        {
            appViewModel.openNewGroupEditor()
        })
        items.append(.submenu(
            tr("ui.groups.edit"),
            isDisabled: !appViewModel.canStartProxyProviderEdit || document.groups.isEmpty,
            items: document.groups.map { group in
                .action(group.name) {
                    appViewModel.openGroupEditor(group.name)
                }
            }))
        return items
    }

    var proxyGroupsSection: some View {
        let groups = rootViewModel.sections.groups

        return VStack(alignment: .leading, spacing: T.space6) {
            self.nodesSectionHeader(
                tr("ui.section.proxy_groups"),
                symbol: "point.3.connected.trianglepath.dotted",
                count: "\(groups.count)")
            {
                HStack(spacing: T.space2) {
                    self.compactIconMenu(
                        symbol: "ellipsis.circle",
                        label: tr("ui.groups.options"),
                        tint: nativeInfo.opacity(T.Opacity.solid),
                        size: T.compactRowHeight,
                        fontSize: T.FontSize.callout,
                        items: self.proxyGroupMenuItems)
                    self.compactTopIcon(
                        sortGroupNodesByLatency ? "timer" : "list.number",
                        label: tr(
                            sortGroupNodesByLatency
                                ? "ui.action.sort_nodes_default"
                                : "ui.action.sort_nodes_by_latency"),
                        toneOverride: nativeTeal)
                    {
                        sortGroupNodesByLatency.toggle()
                    }
                    .help(
                        tr(
                            sortGroupNodesByLatency
                                ? "ui.action.sort_nodes_default"
                                : "ui.action.sort_nodes_by_latency"))

                    self.compactTopIcon(
                        showLatencyHistory ? "chart.bar.xaxis" : "chart.bar",
                        label: tr(
                            showLatencyHistory
                                ? "ui.action.hide_latency_history"
                                : "ui.action.show_latency_history"),
                        toneOverride: nativeTeal)
                    {
                        showLatencyHistory.toggle()
                    }
                    .help(
                        tr(
                            showLatencyHistory
                                ? "ui.action.hide_latency_history"
                                : "ui.action.show_latency_history"))

                    self.compactTopIcon(
                        hideHiddenProxyGroups ? "eye.slash" : "eye",
                        label: tr(
                            hideHiddenProxyGroups
                                ? "ui.action.show_hidden_proxy_groups"
                                : "ui.action.hide_hidden_proxy_groups"),
                        toneOverride: nativeIndigo)
                    {
                        hideHiddenProxyGroups.toggle()
                    }
                    .help(
                        tr(
                            hideHiddenProxyGroups
                                ? "ui.action.show_hidden_proxy_groups"
                                : "ui.action.hide_hidden_proxy_groups"))

                    self.compactTopIcon(
                        "stethoscope",
                        label: tr("ui.network_checks.title"),
                        toneOverride: nativeInfo)
                    {
                        appViewModel.networkCheckContext = .current
                    }

                    self.compactTopIcon(
                        "gauge",
                        label: tr("ui.action.test_latency"),
                        toneOverride: nativeTeal)
                    {
                        await appViewModel.refreshAllGroupLatencies(includeHiddenGroups: !hideHiddenProxyGroups)
                    }
                    .help(tr("ui.action.test_latency"))
                }
            }

            if groups.isEmpty && rootViewModel.sections.global == nil {
                SheetNote(text: tr("ui.empty.proxy_groups")).padding(.vertical, T.space8)
            } else {
                VStack(spacing: T.space2) {
                    ForEach(groups, id: \.name) { group in
                        self.proxyGroupInlineRow(group)
                    }
                }
            }
        }
        .appSectionCard()
    }

    func proxyGroupInlineRow(_ group: ProxyGroup, isGlobalExit: Bool = false) -> some View {
        let summary = isGlobalExit ? appViewModel.globalExitSummary() : nil
        let currentNode = group.now ?? tr("ui.common.na")
        let resolved = !isGlobalExit || summary != nil
        let delaySamples = resolved ? appViewModel.delaySamples(group: group.name, node: currentNode, fallbackToGroupHistory: true) : []
        let delayText = resolved ? appViewModel.delayText(group: group.name, node: currentNode, fallbackToGroupHistory: true) : tr("ui.common.unknown")
        let iconURL = self.proxyGroupIconURL(group)
        let hovered = hoveredProxyGroupName == group.name
        let focused = focusedProxyGroupName == group.name
        let testing = proxyStore.groupLatencyLoading.contains(group.name)
        let revealed = hovered || focused || testing

        return HStack(spacing: T.space4) {
            ProxyGroupInlinePopoverRow(
                appViewModel: self.appViewModel,
                proxyStore: self.proxyStore,
                group: group,
                testing: testing,
                iconURL: iconURL,
                sortGroupNodesByLatency: sortGroupNodesByLatency,
                canEditGroup: self.canEditProxyGroup(named: group.name),
                sortedNodes: { self.sortedGroupNodes($0) },
                defaultNodes: { self.defaultGroupNodes($0) },
                iconURLForGroup: { self.proxyGroupIconURL($0) },
                anchorLabel: {
                    GeometryReader { geo in
                        let columns = self.proxyGroupMainColumnWidths(totalWidth: geo.size.width)
                        HStack(spacing: T.space6) {
                            if isGlobalExit {
                                self.globalExitLabel(group: group, summary: summary)
                            } else {
                                Group {
                                    if let iconURL {
                                        self.proxyGroupLeadingIcon(iconURL)
                                    } else {
                                        Image(systemName: "point.3.connected.trianglepath.dotted")
                                            .font(.app(size: T.FontSize.callout)).foregroundStyle(self.nativeIndigo)
                                    }
                                }
                                .frame(width: 18).accessibilityHidden(true)
                                Text(group.name)
                                    .font(.app(size: T.FontSize.body, weight: .semibold))
                                    .foregroundStyle(nativePrimaryLabel).lineLimit(1).truncationMode(.tail)
                                    .frame(width: columns.name, alignment: .leading)
                                Text(currentNode)
                                    .font(.app(size: T.FontSize.subheadline)).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                                    .frame(width: columns.current, alignment: .trailing)
                            }
                            self.delayBadge(samples: delaySamples, fallbackText: delayText, showsHistory: showLatencyHistory)
                                .frame(width: columns.delay, alignment: .trailing)
                                .overlay(alignment: .bottomTrailing) {
                                    LatencyAgeView(sample: resolved ? appViewModel.latencySamples(group: group.name, node: currentNode, fallbackToGroupHistory: true).last : nil,
                                                   language: language, interval: group.interval)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .offset(y: 12).opacity(revealed ? 1 : 0).accessibilityHidden(!revealed)
                                }
                        }
                        .frame(maxHeight: .infinity, alignment: .center)
                    }
                    .frame(height: 40)
                    .contentShape(Rectangle())
                    .help(isGlobalExit ? (summary?.fullChainText ?? tr("ui.groups.global_unknown")) + " · " + delayText
                                        : group.name + "\n" + currentNode + " · " + delayText)
                })
            .focused($focusedProxyGroupName, equals: group.name)
            .accessibilityAction(named: Text(tr("ui.action.test_latency"))) {
                Task { await appViewModel.refreshGroupLatency(group) }
            }
            .nativeContextMenu {
                self.proxyGroupRowContextMenu(for: group)
            }
            self.compactAsyncIconButton(symbol: "gauge", label: tr("ui.action.test_latency"), tint: nativeTeal,
                                        isLoading: testing, size: 22, fontSize: T.FontSize.callout, isRevealed: revealed) {
                await appViewModel.refreshGroupLatency(group)
            }
        }
        .padding(.horizontal, T.space4)
        .background(nativeHoverRowBackground(hovered || focused))
        .onHover { hoveredProxyGroupName = self.nextHovered(current: hoveredProxyGroupName, target: group.name, isHovering: $0) }
    }

    private func globalExitLabel(group: ProxyGroup, summary: ProxySelectionSummary?) -> some View {
        HStack(spacing: T.space8) {
            IconBadge(symbol: "globe", tint: nativeAccent, size: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: T.space2) {
                HStack(spacing: T.space4) {
                    Text(verbatim: group.name)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 8))
                }
                .font(.app(size: T.FontSize.caption, weight: .semibold)).foregroundStyle(nativeSecondaryLabel)
                Text(verbatim: summary?.inlineText ?? tr("ui.groups.global_unknown"))
                    .font(.app(size: T.FontSize.body, weight: .semibold))
                    .foregroundStyle(nativePrimaryLabel).lineLimit(1).truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary?.fullChainText ?? tr("ui.groups.global_unknown"))
    }

    private func canEditProxyGroup(named groupName: String) -> Bool {
        self.appViewModel.canEditNativeProxyGroup(groupName)
    }

    private func proxyGroupRowContextMenu(for group: ProxyGroup) -> [CompactMenuItem] {
        let model = self.appViewModel
        var items: [CompactMenuItem] = [
            .action(tr("ui.action.test_latency"), symbol: "gauge") {
                Task { await model.refreshGroupLatency(group) }
            },
            .action(tr("ui.batch_unlock.menu_action"), symbol: "sparkles") {
                model.networkCheckContext = .batch(.group(group.name))
            },
            .action(tr("ui.batch_ip_quality.menu_action"), symbol: "checkmark.shield") {
                model.networkCheckContext = .ipQuality(.group(group.name))
            },
            .action(tr("ui.diagnostics.group_details"), symbol: "info.circle") {
                model.proxyGroupDetailName = group.name
            },
        ]
        if self.canEditProxyGroup(named: group.name) {
            items.append(.action(tr("ui.groups.edit"), symbol: "pencil") {
                model.openGroupEditor(group.name)
            })
        }
        if let visibility = CompactMenuItem.groupVisibility(named: group.name, model: model) {
            items.append(visibility)
        }
        return items
    }

    private func proxyGroupMainColumnWidths(totalWidth: CGFloat) -> (name: CGFloat, current: CGFloat, delay: CGFloat) {
        let available = max(0, totalWidth - 18 - T.space6 * 3)
        let delay = min(available, showLatencyHistory ? 78 : 60)
        let name = floor((available - delay) * 0.46)
        return (name, max(0, available - delay - name), delay)
    }

    func proxyGroupLeadingIcon(_ iconURL: URL) -> some View {
        ProxyGroupIconView(url: iconURL)
            .frame(
                width: T.rowLeadingIcon,
                height: T.rowLeadingIcon,
                alignment: .center)
    }

    func proxyGroupIconURL(_ group: ProxyGroup) -> URL? {
        guard let icon = group.icon else { return nil }
        return URL(string: icon)
    }

    func nodesSectionHeader(_ title: String, symbol: String, count: String? = nil,
                            @ViewBuilder trailing: @escaping () -> some View = { EmptyView() }) -> some View {
        AppSectionHeader(title, symbol: symbol, count: count, trailing: trailing)
    }

    func popoverHeader(
        name: String,
        count: Int,
        @ViewBuilder leading: () -> some View = { EmptyView() },
        @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View
    {
        VStack(spacing: 0) {
            HStack(spacing: T.space1) {
                leading()

                Text(name)
                    .font(.app(size: T.FontSize.body, weight: .semibold))
                    .foregroundStyle(nativePrimaryLabel)
                    .lineLimit(1)

                Text("\(count)")
                    .font(.app(size: T.FontSize.caption, weight: .medium))
                    .foregroundStyle(nativeSecondaryLabel)
                    .padding(.horizontal, T.space4)
                    .padding(.vertical, T.space1)
                    .background(nativeBadgeCapsule())

                Spacer(minLength: 0)

                trailing()
            }
            .padding(.horizontal, T.space4)
            .padding(.bottom, T.space2)

            Divider()
                .overlay(nativeSeparator)
                .padding(.bottom, T.space1)
        }
    }

    func orderedUniqueNames(_ names: [String]) -> [String] {
        var seen: Set<String> = []
        var ordered: [String] = []
        ordered.reserveCapacity(names.count)
        for name in names where !name.isEmpty {
            if seen.insert(name).inserted {
                ordered.append(name)
            }
        }
        return ordered
    }

    func sortedGroupNodes(_ group: ProxyGroup) -> [String] {
        self.sortedNodes(names: group.all, latencyForNode: { appViewModel.delayValue(group: group.name, node: $0) })
    }

    func defaultGroupNodes(_ group: ProxyGroup) -> [String] {
        self.orderedUniqueNames(group.all)
    }

    private func sortedNodes(names: [String], latencyForNode: (String) -> Int?) -> [String] {
        let unique = self.orderedUniqueNames(names)
        let delays = Dictionary(uniqueKeysWithValues: unique.compactMap { name in latencyForNode(name).map { (name, $0) } })
        let sorted = unique.sorted { lhs, rhs in
            let cmp = self.compareLatency(lhs: delays[lhs], rhs: delays[rhs], ascending: true)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
        return sorted
    }
}

struct ProxyGroupPopoverBody<Header: View, Row: View>: View {
    let nodes: [String]
    let folded: Set<String>
    let selectedNode: String?
    let typeForNode: (String) -> String?
    let timedOut: Set<String>
    let delayForNode: (String) -> Int?
    let language: AppLanguage
    var hiddenNodes: Set<String> = []
    var disabledNodes: Set<String> = []
    var onReenable: ((String) -> Void)? = nil
    @ViewBuilder let header: () -> Header
    @ViewBuilder let row: (String) -> Row

    @State private var showsHidden = false
    @State private var showsDisabled = false

    var body: some View {
        let hiddenCount = self.nodes.lazy.filter { self.hiddenNodes.contains($0) }.count
        let disabledTab = self.showsDisabled && !self.disabledNodes.isEmpty
        let visible = ProxyGroupNodeVisibility.displayed(self.nodes, hidden: self.hiddenNodes, showHidden: self.showsHidden)
        VStack(alignment: .leading, spacing: 0) {
            self.header()
            if hiddenCount > 0 || !self.disabledNodes.isEmpty {
                HStack(spacing: T.space4) {
                    if hiddenCount > 0 && !disabledTab {
                        self.filterChip(title: self.text("ui.nodes.visibility.hidden"),
                                        count: hiddenCount, selected: self.showsHidden) { self.showsHidden.toggle() }
                            .help(self.text("ui.nodes.visibility.help"))
                            .accessibilityAddTraits(self.showsHidden ? .isSelected : [])
                    }
                    if !self.disabledNodes.isEmpty {
                        self.filterChip(title: self.text("ui.nodes.eligibility.disabled"),
                                        count: self.disabledNodes.count, selected: disabledTab) { self.showsDisabled.toggle() }
                            .help(self.text("ui.nodes.eligibility.disabled_help"))
                            .accessibilityAddTraits(disabledTab ? .isSelected : [])
                    }
                }
                .padding(.horizontal, T.space4).padding(.bottom, T.space4)
            }

            if disabledTab {
                self.disabledList
            } else if visible.isEmpty && hiddenCount > 0 {
                SheetNote(text: self.text("ui.nodes.visibility.all_hidden"), symbol: "eye.slash")
                    .padding(.horizontal, T.space4)
            } else {
                FoldableNodesList(nodes: visible, folded: self.folded, timedOut: self.timedOut, language: self.language,
                                  typeForNode: self.typeForNode, delayForNode: self.delayForNode,
                                  embedsScrollView: true, selectedNode: self.selectedNode, row: self.row)
            }
        }
    }

    private func text(_ key: String) -> String { L10n.t(key, language: self.language) }

    private var disabledList: some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: T.space2) {
                ForEach(self.disabledNodes.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }), id: \.self) { node in
                    HStack(spacing: T.space6) {
                        Image(systemName: "nosign").foregroundStyle(self.nativeSecondaryLabel).accessibilityHidden(true)
                        Text(verbatim: node).lineLimit(1).truncationMode(.middle).help(node)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let onReenable {
                            Button(self.text("ui.nodes.eligibility.enable_short")) { onReenable(node) }
                                .appBorderedButtonStyle().controlSize(.small)
                        }
                    }
                    .font(.app(size: T.FontSize.caption))
                    .padding(.horizontal, T.space6).frame(minHeight: 32)
                }
            }
        }
        .background { PanelScrollIndicatorGuard() }
        .scrollIndicators(.hidden)
    }
}

struct FoldableNodesList<Row: View>: View {
    let nodes: [String]
    let folded: Set<String>
    let timedOut: Set<String>
    let language: AppLanguage
    let typeForNode: (String) -> String?
    let delayForNode: (String) -> Int?
    var embedsScrollView = false
    var selectedNode: String?
    @ViewBuilder let row: (String) -> Row

    @State private var filter = ProxyNodeFilter()
    @State private var frozenOrder: [String]?
    @State private var expanded = false
    @State private var unfilteredPosition = PanelScrollOffset()

    static func initialSelectionCenterFraction(
        selectedNode: String?,
        visible: [String],
        hasFoldedSection: Bool) -> CGFloat?
    {
        guard let selectedNode,
              !visible.isEmpty,
              let index = visible.firstIndex(of: selectedNode)
        else { return nil }
        let totalSlots = visible.count + (hasFoldedSection ? 1 : 0)
        return (CGFloat(index) + 0.5) / CGFloat(totalSlots)
    }

    var body: some View {
        let result = self.filter.evaluate(self.frozenOrder ?? self.nodes, folded: self.folded, timedOut: self.timedOut,
                                          typeForNode: self.typeForNode, delayForNode: self.delayForNode)
        VStack(alignment: .leading, spacing: 0) {
            if self.nodes.count > 12 || !self.filter.query.isEmpty {
                self.filterTextField(self.text("ui.groups.search_nodes"), text: self.$filter.query,
                                     clearLabel: self.text("ui.action.clear_search"))
                    .padding(.horizontal, T.space4).padding(.bottom, T.space4)
            }
            HStack(spacing: T.space4) {
                self.filterChip(title: self.text("ui.nodes.available_only"), selected: self.filter.onlyAvailable) {
                    self.filter.onlyAvailable.toggle()
                }
                .help(self.text("ui.nodes.available_only.help"))
                .accessibilityAddTraits(self.filter.onlyAvailable ? .isSelected : [])
                if result.protocols.count >= 2 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: T.space4) {
                            self.protocolChip(nil, selection: result.selectedProtocol)
                            ForEach(result.protocols, id: \.self) { self.protocolChip($0, selection: result.selectedProtocol) }
                        }
                        .background { PanelScrollIndicatorGuard() }
                    }
                }
            }
            .padding(.horizontal, T.space4).padding(.bottom, T.space4)

            if self.embedsScrollView {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        self.rows(result.sections)
                            .background { PanelScrollIndicatorGuard() }
                            .background {
                                if self.filter == ProxyNodeFilter() {
                                    let initialFraction = Self.initialSelectionCenterFraction(
                                        selectedNode: self.selectedNode,
                                        visible: result.sections.visible,
                                        hasFoldedSection: !result.sections.folded.isEmpty)
                                    PanelScrollCheckpoint(
                                        position: self.unfilteredPosition,
                                        initialCenterFraction: initialFraction,
                                        onReady: initialFraction == nil ? nil : {
                                            guard self.filter == ProxyNodeFilter(),
                                                  let selectedNode,
                                                  result.sections.visible.contains(selectedNode)
                                            else { return }
                                            proxy.scrollTo(selectedNode, anchor: .center)
                                        })
                                }
                            }
                    }
                    // Only the scrolling results change identity. Keep typing focus, frozen order,
                    // and the initial selection intact across filter changes and latency refreshes.
                    .id(self.filter)
                    .scrollIndicators(.hidden)

                }
            } else {
                self.rows(result.sections)
            }
        }
        .onAppear { if self.frozenOrder == nil { self.frozenOrder = self.nodes } }
        .onChange(of: self.nodes) { nodes in
            // Keep existing rows under the pointer when a latency refresh reorders the group.
            let available = Set(nodes)
            let retained = (self.frozenOrder ?? []).filter(available.contains)
            let known = Set(retained)
            self.frozenOrder = retained + nodes.filter { !known.contains($0) }
        }
        .onChange(of: result.protocols) { types in
            if let selected = self.filter.selectedProtocol, types.count < 2 || !types.contains(selected) {
                self.filter.selectedProtocol = nil
            }
        }
    }

    private func text(_ key: String) -> String { L10n.t(key, language: self.language) }

    private func protocolChip(_ type: String?, selection: String?) -> some View {
        let title = type == "Group" ? self.text("ui.nodes.protocol_group") : type ?? self.text("ui.network.filter.transport.all.short")
        return self.filterChip(title: title, selected: type == selection) { self.filter.selectedProtocol = type }
            .accessibilityAddTraits(type == selection ? .isSelected : [])
    }

    @ViewBuilder private func rows(_ sections: ProxyNodeFilter.Sections) -> some View {
        if sections.visible.isEmpty && sections.folded.isEmpty {
            HStack(spacing: T.space8) {
                Text(self.text(self.nodes.isEmpty ? "ui.common.na" : "ui.empty.nodes.no_match"))
                    .font(.app(size: T.FontSize.caption)).foregroundStyle(self.nativeSecondaryLabel)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !self.nodes.isEmpty {
                    Button(self.text("ui.action.reset_filters")) { self.filter = ProxyNodeFilter() }
                        .appBorderedButtonStyle().controlSize(.small)
                }
            }
            .padding(.horizontal, T.space6).padding(.vertical, T.space4)
        } else {
            LazyVStack(spacing: 0) {
                ForEach(sections.visible, id: \.self) { node in self.row(node).id(node) }
                if !sections.folded.isEmpty {
                    DisclosureGroup(L10n.t("ui.groups.timeouts", language: self.language, sections.folded.count), isExpanded: self.$expanded) {
                        ForEach(sections.folded, id: \.self) { node in self.row(node).id(node) }
                    }.padding(.vertical, T.space4)
                }
            }
        }
    }
}

struct ProxyGroupPopoverNodeItem: View {
    let title: String
    let typeText: String?
    var resolvedSelectionText: String? = nil
    var selectionChainHelpText: String? = nil
    var dialerProxy: String? = nil
    let delayText: String
    let delaySamples: [Int]
    let latestSample: ProxyLatencySample?
    let language: AppLanguage
    let isTesting: Bool
    let selected: Bool
    let testLatencyLabel: String
    var isSubgroupExpanded: Bool = false
    var expandSubgroupDirection: PanelAttachmentSide? = nil
    var expandSubgroupLabel: String? = nil
    var onToggleSubgroup: (() -> Void)? = nil
    var onRowHoverChanged: ((Bool) -> Void)? = nil
    var hiddenInGroup = false
    let onTestLatency: () async -> Void
    // Automatic groups are inspectable without making their member rows selection buttons.
    let action: (() -> Void)?

    @State private var isHovered = false
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @AppStorage("miholens.proxy.group.show_latency_history") private var showLatencyHistory = false

    private static let indicatorWidth: CGFloat = 12

    var body: some View {
        if let resolvedSelectionText {
            let chain = self.selectionChainHelpText ?? "\(self.title) → \(resolvedSelectionText)"
            let details = [self.typeText, self.delayText].compactMap { $0 }.joined(separator: " · ")
            self.row(height: 46) {
                self.selectionControl {
                    VStack(alignment: .leading, spacing: T.space2) {
                        HStack(spacing: T.space6) {
                            self.selectionIndicator
                            self.nodeTitle
                            self.hiddenBadge
                            self.dialerTag
                            if let typeText { SemanticTag(text: typeText, tint: self.nativeTeal).fixedSize() }
                            Spacer(minLength: 0)
                        }
                        Text(verbatim: "↳ \(resolvedSelectionText)")
                            .font(.app(size: T.FontSize.caption, weight: .regular))
                            .foregroundStyle(self.selected ? self.nativeAccent : self.nativeSecondaryLabel)
                            .lineLimit(1).truncationMode(.middle)
                            .padding(.leading, Self.indicatorWidth + T.space6)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .accessibilityLabel(self.title)
                .accessibilityValue(L10n.t("ui.groups.selection_and_latency", language: self.language, resolvedSelectionText, self.delayText))
            }
            .help(chain + "\n" + details)
        } else {
            self.row(height: 40) {
                self.selectionControl {
                    HStack(spacing: T.space6) {
                        self.selectionIndicator
                        self.nodeTitle
                        self.hiddenBadge
                        self.dialerTag
                        Spacer(minLength: 0)
                        if let typeText { SemanticTag(text: typeText, tint: self.nativeTeal) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
            }
        }
    }

    @ViewBuilder private func selectionControl<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        if let action = self.action {
            Button(action: action, label: label)
                .buttonStyle(.plain).focused(self.$isFocused)
        } else {
            label().accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private var dialerTag: some View {
        if let dialer = self.dialerProxy.trimmedNonEmpty {
            let label = L10n.t("ui.nodes.dialer_proxy", language: self.language, dialer)
            HStack(spacing: T.space2) {
                Image(systemName: "link").accessibilityHidden(true)
                Text(verbatim: dialer).lineLimit(1).truncationMode(.middle)
            }
            .font(.app(size: T.FontSize.micro, weight: .medium)).foregroundStyle(self.nativeIndigo)
            .padding(.horizontal, T.space4).padding(.vertical, T.space1)
            .background(self.nativeIndigo.opacity(0.10), in: Capsule())
            .frame(maxWidth: 74, alignment: .leading).help(label).accessibilityLabel(label)
        }
    }

    private var selectionIndicator: some View {
        Image(systemName: self.selected ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(self.selected ? self.nativeAccent : self.nativeSecondaryLabel)
            .font(.app(size: T.FontSize.caption)).frame(width: Self.indicatorWidth).accessibilityHidden(true)
    }

    @ViewBuilder private var hiddenBadge: some View {
        if self.hiddenInGroup {
            let label = L10n.t("ui.nodes.visibility.hidden_label", language: self.language)
            Label(label, systemImage: "eye.slash")
                .labelStyle(.iconOnly).font(.app(size: T.FontSize.caption))
                .foregroundStyle(self.nativeSecondaryLabel).help(label)
        }
    }

    private var nodeTitle: some View {
        Text(self.title)
            .font(.app(size: T.FontSize.callout, weight: self.selected ? .semibold : .regular))
            .foregroundStyle(self.nativePrimaryLabel).lineLimit(1).truncationMode(.middle)
    }

    private func row(height: CGFloat, @ViewBuilder selection: () -> some View) -> some View {
        let revealed = self.isHovered || self.isFocused
        let badge = self.delayBadge(samples: self.delaySamples, fallbackText: self.delayText, showsHistory: self.showLatencyHistory)
        let age = LatencyAgeView(sample: self.latestSample, language: self.language)
            .fixedSize(horizontal: true, vertical: false)
            .offset(y: 12).opacity(revealed || self.isTesting ? 1 : 0)
            .accessibilityHidden(!revealed && !self.isTesting)
        return HStack(spacing: T.space6) {
            selection()
                .accessibilityAddTraits(self.selected ? .isSelected : [])
            if self.resolvedSelectionText != nil {
                ZStack(alignment: .bottomTrailing) { badge; age }.fixedSize()
            } else {
                badge.fixedSize().overlay(alignment: .bottomTrailing) { age }
            }
            self.compactAsyncIconButton(symbol: "gauge", label: self.testLatencyLabel, tint: self.nativeTeal,
                                        isLoading: self.isTesting, size: 20, fontSize: T.FontSize.caption,
                                        isRevealed: revealed || (self.resolvedSelectionText != nil && self.voiceOverEnabled), action: self.onTestLatency)
            if let expandDirection = self.expandSubgroupDirection, let onToggleSubgroup = self.onToggleSubgroup {
                let symbol = expandDirection == .left ? "chevron.left" : "chevron.right"
                let label = self.expandSubgroupLabel ?? self.title
                Button(action: onToggleSubgroup) {
                    Image(systemName: symbol)
                        .font(.app(size: T.FontSize.caption, weight: .semibold))
                        .foregroundStyle(self.isSubgroupExpanded ? self.nativeAccent : self.nativeSecondaryLabel.opacity(revealed ? 1 : 0.65))
                        .frame(width: 18, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(label)
                .accessibilityLabel(label)
                .accessibilityAddTraits(self.isSubgroupExpanded ? .isSelected : [])
            }
        }
        .padding(.horizontal, T.space6).frame(height: height)
        .background(
            (self.selected || self.isSubgroupExpanded
                ? self.nativeAccent.opacity(self.selected ? 0.10 : 0.08)
                : self.isHovered ? Color.primary.opacity(0.04) : .clear),
            in: RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous))
        .onHover { hovering in
            self.isHovered = hovering
            self.onRowHoverChanged?(hovering)
        }
    }
}

/// Keep the primary list in one structural position: moving it between conditional
/// branches recreates its scroll view, search state and initial selection scroll.
struct ProxyCascadeColumns<Primary: View, Secondary: View>: View {
    let layout: AttachedCascadeLayout
    @ViewBuilder let primary: () -> Primary
    @ViewBuilder let secondary: (Bool) -> Secondary

    private var primaryWidth: CGFloat {
        if case let .split(_, width, _) = layout { return width }
        return layout.totalWidth
    }

    private var drilling: Bool {
        if case .drillDown = layout { return true }
        return false
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if case .split(.left, _, _) = layout {
                secondary(false).frame(maxWidth: .infinity, alignment: .leading)
                divider
            }
            ZStack(alignment: .topLeading) {
                primary()
                    .opacity(drilling ? 0 : 1)
                    .allowsHitTesting(!drilling)
                    .accessibilityHidden(drilling)
                    .disabled(drilling)
                if drilling { secondary(true) }
            }
            .frame(width: max(1, primaryWidth - T.space8 * 2), alignment: .leading)
            if case .split(.right, _, _) = layout {
                divider
                secondary(false).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var divider: some View {
        Divider().padding(.horizontal, T.space4).padding(.vertical, T.space2)
    }
}

private struct ProxyGroupInlinePopoverRow<Anchor: View>: TranslatingView {
    @ObservedObject var appViewModel: AppViewModel
    @ObservedObject var proxyStore: ProxyStore

    let group: ProxyGroup
    let testing: Bool
    let iconURL: URL?
    let sortGroupNodesByLatency: Bool
    let canEditGroup: Bool
    let sortedNodes: (ProxyGroup) -> [String]
    let defaultNodes: (ProxyGroup) -> [String]
    let iconURLForGroup: (ProxyGroup) -> URL?
    @ViewBuilder let anchorLabel: () -> Anchor

    @State private var expandedSubgroupName: String?
    @State private var placement = AttachedPopoverPlacementInfo(
        attachmentSide: .right,
        sideAvailableWidth: AttachedCascadeLayout.defaultPrimaryWidth + AttachedCascadeLayout.dividerWidth + AttachedCascadeLayout.defaultSecondaryWidth,
        resolvedWidth: AttachedCascadeLayout.defaultPrimaryWidth)
    @State private var isHoveringSecondaryColumn = false
    @State private var hoverIntent = SubgroupHoverIntent()

    private var activeSubgroup: NestedProxyGroupResolver.Target? {
        guard let expandedSubgroupName else { return nil }
        return NestedProxyGroupResolver.resolve(
            named: expandedSubgroupName,
            in: self.proxyStore.proxyGroups,
            ancestors: [self.group.name])
    }

    private var cascadeLayout: AttachedCascadeLayout {
        AttachedCascadeLayout.resolve(
            isExpanded: self.activeSubgroup != nil,
            side: self.placement.attachmentSide,
            sideAvailableWidth: self.placement.sideAvailableWidth)
    }

    var body: some View {
        let layout = self.cascadeLayout
        AttachedPopoverMenu(
            width: layout.totalWidth,
            allowsKeyFocus: true,
            embedsScrollView: false,
            onVisibilityChanged: { visible in
                if !visible {
                    self.resetSubgroupState()
                }
            },
            onPlacementChanged: { next in
                if self.placement != next {
                    self.placement = next
                }
            },
            onCancel: {
                guard self.expandedSubgroupName != nil else { return false }
                self.resetSubgroupState()
                return true
            },
            label: { _ in
                self.anchorLabel()
            },
            content: { dismiss in
                self.popoverContent(layout: layout, dismiss: dismiss)
                    .environmentObject(self.appViewModel)
                    .environmentObject(self.proxyStore)
            })
            .onDisappear {
                self.resetSubgroupState()
            }
            .onChange(of: self.activeSubgroup?.group.name) { activeName in
                if activeName == nil, self.expandedSubgroupName != nil {
                    self.resetSubgroupState()
                }
            }
    }

    private func popoverContent(layout: AttachedCascadeLayout, dismiss: @escaping () -> Void) -> some View {
        ProxyCascadeColumns(layout: layout) {
            self.primaryColumn(dismiss: dismiss, expandDirection: self.placement.attachmentSide)
        } secondary: { showsBackButton in
            if let target = self.activeSubgroup {
                self.secondaryColumn(target: target, showsBackButton: showsBackButton, dismiss: dismiss)
            }
        }
    }

    private func primaryColumn(dismiss: @escaping () -> Void, expandDirection: PanelAttachmentSide) -> some View {
        let nodes = self.sortGroupNodesByLatency ? self.sortedNodes(self.group) : self.defaultNodes(self.group)
        let folded = self.appViewModel.foldedNodes(in: self.group)
        let ancestors: Set<String> = [self.group.name]
        let hidden = self.appViewModel.hiddenNodes(inProxyGroup: self.group.name)
        let disabled = self.appViewModel.configuredDisabledNodes(inProxyGroup: self.group.name)
        return ProxyGroupPopoverBody(
            nodes: nodes,
            folded: folded,
            selectedNode: self.group.now,
            typeForNode: { self.proxyStore.proxyNodeTypes[$0] },
            timedOut: self.proxyStore.timedOutNodes,
            delayForNode: { self.appViewModel.delayValue(group: self.group.name, node: $0) },
            language: self.language,
            hiddenNodes: hidden,
            disabledNodes: disabled,
            onReenable: { self.openReenable(node: $0, group: self.group.name, dismiss: dismiss) },
            header: {
                self.groupHeader(name: self.group.name, count: self.group.all.count, iconURL: self.iconURL) {
                    HStack(spacing: T.space2) {
                        if self.canEditGroup {
                            self.compactIconButton(
                                symbol: "pencil",
                                label: self.tr("ui.groups.edit"),
                                tint: self.nativeInfo.opacity(T.Opacity.solid),
                                size: T.compactRowHeight,
                                fontSize: T.FontSize.callout)
                            {
                                dismiss()
                                self.appViewModel.openGroupEditor(self.group.name)
                            }
                        }
                        self.compactIconButton(
                            symbol: "info.circle",
                            label: self.tr("ui.diagnostics.group_details"),
                            tint: self.nativeInfo.opacity(T.Opacity.solid),
                            size: T.compactRowHeight,
                            fontSize: T.FontSize.callout)
                        {
                            dismiss()
                            self.appViewModel.proxyGroupDetailName = self.group.name
                        }
                        self.groupHealthcheckButton(group: self.group, isLoading: self.testing)
                    }
                }
                SheetNote(text: self.tr("ui.diagnostics.popover_note"))
                    .padding(.horizontal, T.space4).padding(.bottom, T.space6)
            },
            row: { node in
                let samples = self.appViewModel.delaySamples(group: self.group.name, node: node)
                let summary = self.appViewModel.resolvedProxySelectionSummary(for: node)
                let expandableGroup = NestedProxyGroupResolver.resolve(
                    named: node,
                    in: self.proxyStore.proxyGroups,
                    ancestors: ancestors)
                let isExpanded = expandableGroup != nil && self.expandedSubgroupName == node
                ProxyGroupPopoverNodeItem(
                    title: node,
                    typeText: self.proxyStore.proxyNodeTypes[node].trimmedNonEmpty,
                    resolvedSelectionText: summary?.inlineText,
                    selectionChainHelpText: summary?.fullChainText,
                    dialerProxy: self.proxyStore.proxyDialerProxies[node],
                    delayText: self.appViewModel.delayText(group: self.group.name, node: node),
                    delaySamples: samples,
                    latestSample: self.appViewModel.latencySamples(group: self.group.name, node: node).last,
                    language: self.language,
                    isTesting: self.appViewModel.isProxyLatencyTesting(group: self.group.name, node: node),
                    selected: node == self.group.now,
                    testLatencyLabel: self.tr("ui.action.test_latency"),
                    isSubgroupExpanded: isExpanded,
                    expandSubgroupDirection: expandableGroup != nil ? expandDirection : nil,
                    expandSubgroupLabel: expandableGroup.map { self.tr("ui.nodes.expand_subgroup", $0.group.name) },
                    onToggleSubgroup: expandableGroup.map { target in
                        {
                            self.hoverIntent.cancel()
                            if self.expandedSubgroupName == target.group.name {
                                self.expandedSubgroupName = nil
                            } else {
                                self.expandedSubgroupName = target.group.name
                            }
                        }
                    },
                    onRowHoverChanged: { hovering in
                        self.handlePrimaryRowHover(node: node, isExpandableGroup: expandableGroup != nil, hovering: hovering)
                    },
                    hiddenInGroup: hidden.contains(node),
                    onTestLatency: { await self.appViewModel.refreshProxyLatency(group: self.group.name, node: node) },
                    action: {
                        dismiss()
                        Task { await self.appViewModel.switchProxy(group: self.group.name, target: node) }
                    })
                    .nativeContextMenu {
                        CompactMenuItem.groupNodeActions(node: node, group: self.group.name, model: self.appViewModel,
                                                         beforeEditing: { dismiss() })
                    }
            })
    }

    private func secondaryColumn(target: NestedProxyGroupResolver.Target, showsBackButton: Bool,
                                 dismiss: @escaping () -> Void) -> some View {
        let subGroup = target.group
        let allowsMemberSelection = target.memberInteraction == .select
        let nodes = self.sortGroupNodesByLatency ? self.sortedNodes(subGroup) : self.defaultNodes(subGroup)
        let folded = self.appViewModel.foldedNodes(in: subGroup)
        let subTesting = self.proxyStore.groupLatencyLoading.contains(subGroup.name)
        let subIconURL = self.iconURLForGroup(subGroup)
        let hidden = self.appViewModel.hiddenNodes(inProxyGroup: subGroup.name)
        let disabled = self.appViewModel.configuredDisabledNodes(inProxyGroup: subGroup.name)
        return ProxyGroupPopoverBody(
            nodes: nodes,
            folded: folded,
            selectedNode: subGroup.now,
            typeForNode: { self.proxyStore.proxyNodeTypes[$0] },
            timedOut: self.proxyStore.timedOutNodes,
            delayForNode: { self.appViewModel.delayValue(group: subGroup.name, node: $0) },
            language: self.language,
            hiddenNodes: hidden,
            disabledNodes: disabled,
            onReenable: { self.openReenable(node: $0, group: subGroup.name, dismiss: dismiss) },
            header: {
                if showsBackButton {
                    Button {
                        self.resetSubgroupState()
                    } label: {
                        HStack(spacing: T.space4) {
                            Image(systemName: "chevron.left")
                                .font(.app(size: T.FontSize.caption, weight: .semibold))
                            Text(self.tr("ui.nodes.back_to_group", self.group.name))
                                .font(.app(size: T.FontSize.caption, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .foregroundStyle(self.nativeAccent)
                        .padding(.horizontal, T.space4)
                        .padding(.bottom, T.space4)
                    }
                    .buttonStyle(.plain)
                }
                self.groupHeader(name: subGroup.name, count: subGroup.all.count, iconURL: subIconURL) {
                    HStack(spacing: T.space2) {
                        self.groupHealthcheckButton(group: subGroup, isLoading: subTesting)
                        if !showsBackButton {
                            self.compactIconButton(
                                symbol: "xmark",
                                label: self.tr("ui.nodes.collapse_subgroup"),
                                tint: self.nativeSecondaryLabel,
                                size: T.compactRowHeight,
                                fontSize: T.FontSize.caption)
                            {
                                self.resetSubgroupState()
                            }
                        }
                    }
                }
                if !allowsMemberSelection {
                    SheetNote(text: self.tr("ui.nodes.fallback_read_only"))
                        .padding(.horizontal, T.space4).padding(.bottom, T.space6)
                }
            },
            row: { node in
                let samples = self.appViewModel.delaySamples(group: subGroup.name, node: node)
                let summary = self.appViewModel.resolvedProxySelectionSummary(for: node)
                let select: (() -> Void)? = allowsMemberSelection ? {
                    Task { await self.appViewModel.switchProxy(group: subGroup.name, target: node) }
                } : nil
                ProxyGroupPopoverNodeItem(
                    title: node,
                    typeText: self.proxyStore.proxyNodeTypes[node].trimmedNonEmpty,
                    resolvedSelectionText: summary?.inlineText,
                    selectionChainHelpText: summary?.fullChainText,
                    dialerProxy: self.proxyStore.proxyDialerProxies[node],
                    delayText: self.appViewModel.delayText(group: subGroup.name, node: node),
                    delaySamples: samples,
                    latestSample: self.appViewModel.latencySamples(group: subGroup.name, node: node).last,
                    language: self.language,
                    isTesting: self.appViewModel.isProxyLatencyTesting(group: subGroup.name, node: node),
                    selected: node == subGroup.now,
                    testLatencyLabel: self.tr("ui.action.test_latency"),
                    hiddenInGroup: hidden.contains(node),
                    onTestLatency: { await self.appViewModel.refreshProxyLatency(group: subGroup.name, node: node) },
                    action: select)
                    .nativeContextMenu {
                        CompactMenuItem.groupNodeActions(node: node, group: subGroup.name, model: self.appViewModel,
                                                         beforeEditing: { dismiss() })
                    }
            })
            .id(subGroup.name)
            .onHover { hovering in
                self.isHoveringSecondaryColumn = hovering
                if hovering {
                    self.hoverIntent.cancel()
                }
            }
    }

    private func openReenable(node: String, group: String, dismiss: () -> Void) {
        guard let scope = self.appViewModel.proxyGroupOrderScope else { return }
        let change = NativeGroupNodeChange(group: group, node: node, disabled: false)
        guard self.appViewModel.proxyGroupNodeChangeProblem(change, scope: scope) == nil else { return }
        dismiss()
        self.appViewModel.openProxyGroupNodeEdit(change, scope: scope)
    }

    private func groupHeader<Trailing: View>(
        name: String,
        count: Int,
        iconURL: URL?,
        @ViewBuilder trailing: () -> Trailing) -> some View
    {
        HStack(spacing: T.space6) {
            if let iconURL {
                ProxyGroupIconView(url: iconURL)
                    .frame(width: T.rowLeadingIcon, height: T.rowLeadingIcon, alignment: .center)
                    .environmentObject(self.appViewModel)
                    .environment(\.proxyGroupIconCache, self.appViewModel.proxyGroupIconCache)
            }
            Text(name)
                .font(.app(size: T.FontSize.callout, weight: .semibold))
                .foregroundStyle(self.nativePrimaryLabel)
                .lineLimit(1)
                .truncationMode(.tail)
            Text("\(count)")
                .font(.appMono(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(self.nativeSecondaryLabel)
            Spacer(minLength: 0)
            trailing()
        }
        .padding(.horizontal, T.space4)
        .padding(.bottom, T.space6)
    }

    private func groupHealthcheckButton(group: ProxyGroup, isLoading: Bool) -> some View {
        self.compactAsyncIconButton(
            symbol: "gauge",
            label: self.tr("ui.action.test_latency"),
            tint: self.nativeTeal,
            isLoading: isLoading,
            size: T.compactRowHeight,
            fontSize: T.FontSize.callout)
        {
            await self.appViewModel.refreshGroupLatency(group)
        }
    }

    private func handlePrimaryRowHover(node: String, isExpandableGroup: Bool, hovering: Bool) {
        self.hoverIntent.update(node: node, nested: isExpandableGroup, hovering: hovering,
                                expanded: self.expandedSubgroupName) { next in
            guard next != nil || !self.isHoveringSecondaryColumn else { return }
            self.expandedSubgroupName = next
        }
    }

    private func resetSubgroupState() {
        self.hoverIntent.cancel()
        self.isHoveringSecondaryColumn = false
        self.expandedSubgroupName = nil
    }
}

extension View {
    fileprivate func delayBadge(samples: [Int], fallbackText: String, showsHistory: Bool) -> some View {
        HStack(spacing: T.space4) {
            if showsHistory { LatencySignalBars(samples: samples, showsHistory: true) }
            LatencyPillBadge(value: samples.last, text: fallbackText)
        }
    }
}

private struct LatencySignalBars: View {
    let samples: [Int]
    let showsHistory: Bool

    private static let barCount = ProxyDelayHistory.limit
    private static let barWidth: CGFloat = 2
    private static let barSpacing: CGFloat = 1.5
    private static let heights: [CGFloat] = [4, 7, 10, 13]

    private var firstVisibleIndex: Int {
        self.showsHistory ? 0 : Self.barCount - 1
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: Self.barSpacing) {
            ForEach(self.firstVisibleIndex..<Self.barCount, id: \.self) { index in
                RoundedRectangle(cornerRadius: 0.75, style: .continuous)
                    .fill(self.barColor(at: index))
                    .frame(width: Self.barWidth, height: Self.heights[index])
            }
        }
        .frame(height: Self.heights.last, alignment: .bottom)
        .accessibilityHidden(true)
    }

    private func barColor(at index: Int) -> Color {
        let offset = Self.barCount - self.samples.count
        let sampleIndex = index - offset
        guard sampleIndex >= 0, sampleIndex < self.samples.count else {
            return Color(nsColor: .quaternaryLabelColor).opacity(0.35)
        }
        return self.latencyColor(self.samples[sampleIndex])
    }
}
