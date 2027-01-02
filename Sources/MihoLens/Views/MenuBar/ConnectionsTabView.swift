import AppKit
import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct ConnectionsTabView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @EnvironmentObject var connectionsStore: ConnectionsStore
    @AppStorage("miholens.connections.transport_filter") private var storedTransportFilterRawValue =
        ConnectionsTransportFilter.all.rawValue
    @AppStorage("miholens.connections.sort_option") private var storedSortOptionRawValue =
        ConnectionsSortOption.default.rawValue
    @StateObject private var viewModel = ConnectionsViewModel()
    @State private var confirmCloseAll = false
    @FocusState private var isSearchFocused: Bool

    private enum ConnectionsLayout {
        static let topLineSpacing: CGFloat = T.space2
        static let topMetaSpacing: CGFloat = T.space1
        static let secondLineSpacing: CGFloat = T.space2
        static let rowLineHeight: CGFloat = 16
        static let topRuleMinWidth: CGFloat = 26
        static let topPayloadMinWidth: CGFloat = 14
        static let rowContentWidth: CGFloat =
            T.panelWidth
                - (T.panelInset * 2)
                - (T.space4 * 4)
                - T.rowLeadingIcon
                - T.space6
    }

    static let textWidthCache: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 512
        return cache
    }()

    static func clearTextWidthCache() {
        self.textWidthCache.removeAllObjects()
    }

    var body: some View {
        let rows = self.viewModel.visibleRows

        return LazyVStack(alignment: .leading, spacing: T.space8, pinnedViews: [.sectionHeaders]) {
            Section {
                if rows.isEmpty {
                    if self.viewModel.hasActiveFilters, self.sourceCount > 0 {
                        self.emptyFilterCard(
                            self.tr("ui.empty.connections.no_match"),
                            resetTitle: self.tr("ui.action.reset_filters"))
                        {
                            self.viewModel.resetFilters()
                            self.storedTransportFilterRawValue = ConnectionsTransportFilter.all.rawValue
                        }
                    } else if self.sourceCount > 0 {
                        // Rows are filtered off the main actor; do not claim the list is empty meanwhile.
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 64).appSectionCard()
                    } else if self.viewModel.section == .closed {
                        self.emptyCard(self.tr("ui.connections.empty_history"), symbol: "clock.arrow.circlepath")
                    } else {
                        self.runtimeEmptyCard(symbol: "link", title: self.tr("ui.empty.connections"),
                                              message: self.tr("ui.empty.hint.connections"))
                    }
                } else {
                    LazyVStack(spacing: 0) {
                        SeparatedForEach(data: rows, id: \.id, separator: nativeSeparator.opacity(0.4)) { row in
                            self.connectionRow(row)
                        }
                    }
                    .appSectionCard(padding: T.space4)
                }
            } header: {
                self.connectionsControlCard
            }
        }
        .onAppear {
            self.restoreStoredPreferences()
            self.refreshData()
        }
        .onChange(of: self.connectionsStore.revision) { _ in if self.viewModel.section == .active { self.refreshData() } }
        .onChange(of: self.connectionsStore.closedConnections) { _ in if self.viewModel.section == .closed { self.refreshData() } }
        .onChange(of: self.viewModel.section) { _ in self.refreshData() }
        .onChange(of: self.connectionsStore.sessionID) { _ in
            self.confirmCloseAll = false
            if self.viewModel.isPaused { self.viewModel.togglePause(currentConnections: []) }
            self.refreshData()
        }
        .onChange(of: self.viewModel.filterText) { _ in self.refreshData() }
        .onChange(of: self.viewModel.transportFilter) { _ in self.refreshData() }
        .onChange(of: self.viewModel.sortOption) { _ in self.refreshData() }
        .onChange(of: self.viewModel.isPaused) { _ in self.refreshData() }
        .onChange(of: self.appViewModel.searchFocusRequestID) { _ in
            self.isSearchFocused = true
        }
        .alert(self.tr("ui.connections.close_all_confirm_title"), isPresented: self.$confirmCloseAll) {
            Button(self.tr("ui.action.cancel"), role: .cancel) {}
            Button(self.tr("ui.action.close_all"), role: .destructive) {
                self.disconnect(.all)
            }
        } message: {
            let targetName: String = switch self.appViewModel.remoteMachineStore.activeTarget {
            case .local: self.tr("ui.machine.local_label")
            case let .remote(machine): machine.name
            }
            Text(self.tr("ui.connections.close_all_confirm_message", targetName))
        }
    }

    private func refreshData() {
        self.viewModel.updateVisibleConnections(
            from: self.connectionsStore.connections,
            closed: self.connectionsStore.closedConnections,
            searchText: Self.connectionSearchText(for:))
    }

    private func restoreStoredPreferences() {
        let transportFilter = ConnectionsTransportFilter(rawValue: self.storedTransportFilterRawValue) ?? .all
        let sortOption = ConnectionsSortOption(rawValue: self.storedSortOptionRawValue) ?? .default

        self.viewModel.transportFilter = transportFilter
        self.viewModel.sortOption = sortOption

        if self.storedTransportFilterRawValue != transportFilter.rawValue {
            self.storedTransportFilterRawValue = transportFilter.rawValue
        }
        if self.storedSortOptionRawValue != sortOption.rawValue {
            self.storedSortOptionRawValue = sortOption.rawValue
        }
    }

    private func selectTransportFilter(_ filter: ConnectionsTransportFilter) {
        self.viewModel.transportFilter = filter
        self.storedTransportFilterRawValue = filter.rawValue
    }

    private func selectSortOption(_ sortOption: ConnectionsSortOption) {
        self.viewModel.sortOption = sortOption
        self.storedSortOptionRawValue = sortOption.rawValue
    }

    private var sourceCount: Int {
        self.viewModel.section == .closed ? self.connectionsStore.closedConnections.count
            : self.viewModel.pausedTotalCount ?? self.connectionsStore.connectionsCount
    }

    var connectionsControlCard: some View {
        self.tabControlCard {
            HStack(spacing: T.space6) {
                Picker(self.tr("ui.tab.connections"), selection: self.$viewModel.section) {
                    Text(self.tr("ui.connections.active_count", self.connectionsStore.connectionsCount)).tag(ConnectionListSection.active)
                    Text(self.tr("ui.connections.closed_count", self.connectionsStore.closedConnections.count)).tag(ConnectionListSection.closed)
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small)
                self.connectionScopeAction
            }
            HStack(spacing: T.space6) {
                self.connectionsFilterMenu
                self.connectionsSortMenu

                Spacer(minLength: 0)

                self.fractionSummaryBadge(
                    current: self.viewModel.visibleRows.count,
                    total: self.sourceCount)
                    .help(self.viewModel.section == .active && self.sourceCount > ConnectionsViewModel.activeDisplayLimit
                        ? self.tr("ui.connections.limit_hint", self.sourceCount)
                        : self.tr("ui.traffic.connections", self.sourceCount))

                self.compactIconButton(symbol: "chart.bar.xaxis", label: self.tr("ui.traffic_stats.title"),
                                       tint: self.nativeInfo, size: T.compactRowHeight, fontSize: T.FontSize.caption)
                {
                    self.appViewModel.showsTrafficStatistics = true
                }

                if self.viewModel.section == .active {
                    self.compactIconButton(
                        symbol: self.viewModel.isPaused ? "play.fill" : "pause.fill",
                        label: self.tr(self.viewModel.isPaused ? "ui.action.resume_refresh" : "ui.action.pause_refresh"),
                        tint: (self.viewModel.isPaused ? self.nativeWarning : self.nativeInfo).opacity(T.Opacity.solid),
                        baseTint: self.viewModel.isPaused ? self.nativeWarning.opacity(T.Opacity.solid) : self.nativeSecondaryLabel,
                        size: T.compactRowHeight,
                        fontSize: T.FontSize.caption)
                    {
                        self.viewModel.togglePause(currentConnections: self.connectionsStore.connections)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if self.viewModel.section == .active, self.viewModel.isPaused {
                self.pausedBanner {
                    self.viewModel.togglePause(currentConnections: self.connectionsStore.connections)
                }
            }

            self.filterTextField(
                self.tr("ui.placeholder.filter_connection"),
                text: self.$viewModel.filterText,
                focus: self.$isSearchFocused)
        }
    }

    private func pausedBanner(onResume: @escaping () -> Void) -> some View {
        HStack(spacing: T.space6) {
            Image(systemName: "pause.circle.fill")
                .font(.app(size: T.FontSize.caption, weight: .semibold))
                .foregroundStyle(self.nativeWarning)
            Text(self.tr("ui.action.paused_banner"))
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(self.nativeSecondaryLabel)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button(self.tr("ui.action.resume"), action: onResume)
                .buttonStyle(.link)
                .font(.app(size: T.FontSize.caption, weight: .semibold))
        }
        .padding(.horizontal, T.space8)
        .padding(.vertical, T.space4)
        .background(self.nativeWarning.opacity(0.09), in: RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous))
    }

    private var connectionScopeAction: some View {
        Group {
            if self.viewModel.section == .closed {
                Button(self.tr("ui.connections.clear_history")) { self.connectionsStore.clearHistory() }
                    .disabled(self.connectionsStore.closedConnections.isEmpty)
            } else if self.viewModel.hasActiveFilters {
                let ids = self.viewModel.filteredActiveIDs
                Button(self.tr("ui.connections.close_filtered", ids.count)) { self.closeBatch(ids) }
                    .disabled(ids.isEmpty)
            } else {
                Button(self.tr("ui.connections.close_all_menu")) { self.confirmCloseAll = true }
                    .disabled(self.connectionsStore.connections.isEmpty)
            }
        }
        .appBorderedButtonStyle().controlSize(.small).fixedSize()
    }

    private func closeBatch(_ ids: [String]) {
        self.disconnect(.selection(ids))
    }

    @discardableResult
    private func disconnect(_ request: ConnectionsViewModel.CloseRequest) -> Task<Void, Never> {
        let session = self.connectionsStore.sessionID
        return Task {
            guard session == self.connectionsStore.sessionID else { return }
            await self.viewModel.disconnect(request, using: self.appViewModel)
            self.refreshData()
        }
    }

    var connectionsFilterMenu: some View {
        self.compactSelectionMenu(.init(
            selection: self.viewModel.transportFilter,
            options: ConnectionsTransportFilter.allCases,
            symbol: "line.3.horizontal.decrease.circle",
            helpText: self.tr("ui.network.filter.transport"),
            optionTitle: { self.tr($0.titleKey) },
            selectionTitle: { self.tr($0.compactTitleKey) },
            onSelect: { self.selectTransportFilter($0) }))
    }

    var connectionsSortMenu: some View {
        self.compactSelectionMenu(.init(
            selection: self.viewModel.sortOption,
            options: ConnectionsSortOption.allCases,
            symbol: "arrow.up.arrow.down",
            helpText: self.tr("ui.network.sort.label"),
            optionTitle: { self.tr($0.titleKey) },
            selectionTitle: { self.tr($0.compactTitleKey) },
            onSelect: { self.selectSortOption($0) }))
    }

    func connectionRow(_ row: ConnectionListRow) -> some View {
        let conn = row.connection
        let visual = self.connectionVisual(for: conn)
        let hovered = self.viewModel.hoveredConnectionID == row.id
        let hostText = conn.metadata?.host.trimmedNonEmpty
            ?? conn.metadata?.destinationIP.trimmedNonEmpty
            ?? self.tr("ui.common.na")
        let networkType = conn.metadata?.network.trimmedNonEmpty?.uppercased() ?? "--"
        let timeText = row.closedAt?.formatted(date: .omitted, time: .standard) ?? self.connectionTimeOnly(conn.start)
        let upText = ValueFormatter.bytesCompactNoSpace(conn.upload ?? 0)
        let downText = ValueFormatter.bytesCompactNoSpace(conn.download ?? 0)
        let parsedRule = self.parseConnectionRule(conn.rule)
        let ruleTypeText = self.connectionRuleTypeText(conn.rule, fallback: parsedRule?.type)
        let rulePayloadText = conn.rulePayload.trimmedNonEmpty
            ?? parsedRule?.payload.trimmedNonEmpty
            ?? "--"

        return HStack(alignment: .center, spacing: T.space6) {
            Image(systemName: visual.symbol)
                .font(.app(size: T.FontSize.body, weight: .semibold))
                .foregroundStyle(visual.color)
                .frame(
                    width: T.rowLeadingIcon,
                    height: T.rowLeadingIcon,
                    alignment: .center)

            VStack(alignment: .leading, spacing: T.space2) {
                self.connectionRowTopLine(host: hostText, ruleType: ruleTypeText, rulePayload: rulePayloadText)
                self.connectionRowMetrics(time: timeText, network: networkType, up: upText, down: downText)
                    .help(row.closedAt.map { self.tr("ui.connections.closed_at", ValueFormatter.dateTime($0)) } ?? timeText)
                self.connectionsChainsLine(parts: self.connectionChainsParts(conn.chains))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, T.space4)
        .padding(.vertical, T.space8)
        .background(nativeHoverRowBackground(hovered))
        .overlay(alignment: .trailing) {
            if row.closedAt == nil {
                self.connectionRowCloseButton(id: conn.id, hovered: hovered)
                    .padding(.trailing, T.space4)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { self.appViewModel.connectionDetailContext = row }
        .onHover { self.viewModel.hoveredConnectionID = self.nextHovered(
            current: self.viewModel.hoveredConnectionID, target: row.id, isHovering: $0) }
        .nativeContextMenu {
            Self.makeRowMenu(for: row, appViewModel: self.appViewModel, closeOne: { id in
                self.disconnect(.one(id))
            }, closeBatch: self.closeBatch)
        }
    }

    private func connectionRowTopLine(host: String, ruleType: String, rulePayload: String) -> some View {
        let layout = self.connectionsTopLineLayout(
            totalWidth: ConnectionsLayout.rowContentWidth,
            ruleText: ruleType,
            payloadText: rulePayload)

        return HStack(spacing: ConnectionsLayout.topLineSpacing) {
            Text(host)
                .font(.appMono(size: T.FontSize.callout, weight: .medium))
                .foregroundStyle(nativePrimaryLabel)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: layout.hostWidth, alignment: .leading)

            HStack(spacing: ConnectionsLayout.topMetaSpacing) {
                self.connectionsTopBadge(text: ruleType)
                    .frame(width: layout.ruleWidth, alignment: .trailing)
                self.connectionsTopPayload(text: rulePayload)
                    .frame(width: layout.payloadWidth, alignment: .trailing)
            }
            .frame(
                width: layout.ruleWidth + ConnectionsLayout.topMetaSpacing + layout.payloadWidth,
                alignment: .trailing)
        }
        .frame(height: ConnectionsLayout.rowLineHeight)
    }

    private func connectionRowMetrics(time: String, network: String, up: String, down: String) -> some View {
        let columnWidth = max(
            (ConnectionsLayout.rowContentWidth - (ConnectionsLayout.secondLineSpacing * 3)) / 4,
            0)

        return HStack(spacing: ConnectionsLayout.secondLineSpacing) {
            self.connectionsMetricColumn(
                symbol: "clock",
                text: time,
                fallback: self.tr("ui.common.na"),
                width: columnWidth)
            SemanticTag(text: network, tint: network == "UDP" ? self.nativeTeal : self.nativeInfo)
                .frame(width: columnWidth, alignment: .leading)
            self.connectionsMetricColumn(
                symbol: "arrow.up",
                text: up,
                symbolColor: nativeInfo.opacity(T.Opacity.solid),
                textColor: nativeInfo.opacity(T.Opacity.solid),
                spacing: 0,
                truncation: .tail,
                width: columnWidth)
            self.connectionsMetricColumn(
                symbol: "arrow.down",
                text: down,
                symbolColor: nativePositive.opacity(T.Opacity.solid),
                textColor: nativePositive.opacity(T.Opacity.solid),
                spacing: 0,
                truncation: .tail,
                width: columnWidth)
        }
        .frame(height: ConnectionsLayout.rowLineHeight)
    }

    private func connectionRowCloseButton(id: String, hovered: Bool) -> some View {
        self.compactAsyncIconButton(symbol: "xmark", label: self.tr("ui.action.close_connection"),
                                    tint: self.nativeCritical, role: .destructive, size: 22,
                                    fontSize: T.FontSize.caption, isRevealed: hovered) {
            await self.disconnect(.one(id)).value
        }
        .background(
            hovered ? Color(nsColor: .controlBackgroundColor).opacity(0.92) : .clear,
            in: RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous))
    }

    static func makeRowMenu(for row: ConnectionListRow, appViewModel model: AppViewModel,
                            closeOne: @escaping (String) -> Void, closeBatch: @escaping ([String]) -> Void) -> [CompactMenuItem] {
        let conn = row.connection
        var items: [CompactMenuItem] = [
            .action(model.tr("ui.diagnostics.connection_details")) { model.connectionDetailContext = row },
        ]
        if let process = ApplicationRoutingCandidate.from(connection: conn) {
            items.append(.action(
                model.tr("ui.app_rule.for_process"),
                isDisabled: !model.canEditApplicationRules,
                toolTip: model.tr(model.isRemoteTarget ? "ui.quick_rule.local_only" : "ui.app_rule.for_process"))
            {
                Task { await model.openApplicationRuleEditor(selected: process) }
            })
        }
        items.append(.separator)
        items += QuickRuleContextMenu.menuItems(targets: QuickRuleTarget.from(connection: conn), appViewModel: model)
        items.append(.separator)
        if row.closedAt == nil {
            let session = model.connectionsStore.sessionID
            items.append(.action(model.tr("ui.action.close_connection"), role: .destructive, symbol: "xmark.circle") {
                guard session == model.connectionsStore.sessionID else { return }
                closeOne(conn.id)
            })
            func appendBatch(_ scope: ConnectionScope, key: String) {
                let ids = scope.matchingIDs(in: model.connectionsStore.connections)
                if !ids.isEmpty {
                    items.append(.action(model.tr(key), role: .destructive) {
                        guard session == model.connectionsStore.sessionID else { return }
                        closeBatch(ids)
                    })
                }
            }
            if let name = conn.metadata?.process.trimmedNonEmpty { appendBatch(.process(name), key: "ui.connections.close_process") }
            if let host = conn.metadata?.host.trimmedNonEmpty { appendBatch(.host(host), key: "ui.connections.close_host") }
        }
        if let host = model.resolvedConnectionHost(for: conn) {
            items.append(.action(model.tr("ui.action.copy_host"), symbol: "doc.on.doc") {
                model.copyConnectionHost(host)
            })
        }
        items.append(.action(model.tr("ui.action.copy_connection_id"), symbol: "number") {
            model.copyConnectionID(conn.id)
        })
        return items
    }

    func connectionsMetricColumn(
        symbol: String,
        text: String,
        symbolColor: Color = .secondary,
        textColor: Color = .secondary,
        fallback: String? = nil,
        spacing: CGFloat = T.space4,
        truncation: Text.TruncationMode = .middle,
        width: CGFloat) -> some View
    {
        let renderedText = text.isEmpty ? (fallback ?? "") : text

        return HStack(spacing: spacing) {
            Image(systemName: symbol)
                .font(.app(size: T.FontSize.caption, weight: .semibold))
                .foregroundStyle(symbolColor)
                .frame(width: 11, alignment: .leading)
            Text(renderedText)
                .font(.appMono(size: T.FontSize.caption))
                .foregroundStyle(textColor)
                .lineLimit(1)
                .truncationMode(truncation)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: width, alignment: .leading)
    }

    func connectionsTopBadge(text: String) -> some View {
        let upper = text.uppercased()
        let tint = upper.contains("DOMAIN") ? self.nativeTeal : upper.contains("PROCESS") ? self.nativePurple : self.nativeInfo
        return SemanticTag(text: text, tint: tint)
    }

    func connectionsTopPayload(text: String) -> some View {
        Text(text)
            .font(.appMono(size: T.FontSize.caption, weight: .medium))
            .foregroundStyle(nativeSecondaryLabel)
            .lineLimit(1)
            .truncationMode(.middle)
            .minimumScaleFactor(T.minimumScale)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    func connectionsChainsLine(parts: [String]) -> some View {
        let chainText = parts.joined(separator: " > ")
        let displayText = parts.isEmpty ? self.tr("ui.common.na") : chainText

        return HStack(spacing: T.space4) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.app(size: T.FontSize.caption, weight: .semibold))
                .foregroundStyle(nativeSecondaryLabel)
                .frame(width: 11, alignment: .leading)

            Text(displayText)
                .font(.app(size: T.FontSize.caption, weight: .regular))
                .foregroundStyle(nativeSecondaryLabel)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: ConnectionsLayout.rowLineHeight, alignment: .leading)
    }

    func connectionsTopLineLayout(
        totalWidth: CGFloat,
        ruleText: String,
        payloadText: String) -> (hostWidth: CGFloat, ruleWidth: CGFloat, payloadWidth: CGFloat)
    {
        guard totalWidth > 0 else { return (0, 0, 0) }

        let hostMinWidth = floor(totalWidth * 0.5)
        let metaMaxWidth = max(totalWidth - ConnectionsLayout.topLineSpacing - hostMinWidth, 0)

        var ruleWidth = max(
            ConnectionsLayout.topRuleMinWidth,
            self
                .connectionsMonospacedTextWidth(
                    ruleText,
                    size: T.FontSize.micro,
                    weight: .medium) +
                T.space12)
        var payloadWidth = max(
            ConnectionsLayout.topPayloadMinWidth,
            self.connectionsMonospacedTextWidth(
                payloadText,
                size: T.FontSize.caption,
                weight: .medium))
        let desiredMetaWidth = ruleWidth + ConnectionsLayout.topMetaSpacing + payloadWidth

        if desiredMetaWidth > metaMaxWidth {
            var overflow = desiredMetaWidth - metaMaxWidth

            let payloadReducible = max(payloadWidth - ConnectionsLayout.topPayloadMinWidth, 0)
            let payloadReduction = min(overflow, payloadReducible)
            payloadWidth -= payloadReduction
            overflow -= payloadReduction

            if overflow > 0 {
                let ruleReducible = max(ruleWidth - ConnectionsLayout.topRuleMinWidth, 0)
                let ruleReduction = min(overflow, ruleReducible)
                ruleWidth -= ruleReduction
                overflow -= ruleReduction
            }

            if overflow > 0 {
                let metaContentWidth = max(metaMaxWidth - ConnectionsLayout.topMetaSpacing, 0)
                if metaContentWidth <= 0 {
                    ruleWidth = 0
                    payloadWidth = 0
                } else {
                    let total = max(ruleWidth + payloadWidth, 1)
                    let ruleRatio = ruleWidth / total
                    ruleWidth = floor(metaContentWidth * ruleRatio)
                    payloadWidth = max(metaContentWidth - ruleWidth, 0)
                }
            }
        }

        let metaWidth = ruleWidth + ConnectionsLayout.topMetaSpacing + payloadWidth
        let hostWidth = max(totalWidth - ConnectionsLayout.topLineSpacing - metaWidth, hostMinWidth)
        return (hostWidth, ruleWidth, payloadWidth)
    }

    func connectionsMonospacedTextWidth(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        let cacheKey = "\(text)\0\(size)\0\(weight.rawValue)" as NSString
        if let cached = Self.textWidthCache.object(forKey: cacheKey) {
            return CGFloat(cached.doubleValue)
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: size, weight: weight),
        ]
        let width = ceil((text as NSString).size(withAttributes: attributes).width)
        Self.textWidthCache.setObject(NSNumber(value: Double(width)), forKey: cacheKey)
        return width
    }

    func connectionRuleTypeText(_ raw: String?, fallback: String?) -> String {
        let candidate = fallback.trimmedNonEmpty ?? raw.trimmedNonEmpty ?? ""
        guard !candidate.isEmpty else { return "--" }

        let normalized = candidate.uppercased()
        if normalized == "MATCH" || normalized == "FINAL" {
            return "--"
        }
        return candidate
    }

    func connectionChainsParts(_ chains: [String]?) -> [String] {
        Array((chains ?? []).compactMap(\.trimmedNonEmpty).reversed())
    }

    func parseConnectionRule(_ raw: String?) -> (type: String, payload: String?)? {
        guard let raw = raw.trimmedNonEmpty else {
            return nil
        }

        if let open = raw.firstIndex(of: "("), let close = raw.lastIndex(of: ")"), open < close {
            let type = raw[..<open].trimmed
            let payload = raw[raw.index(after: open)..<close].trimmed
            if let type = type.nonEmpty {
                return (type, payload.nonEmpty)
            }
        }

        let commaParts = raw.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
        if commaParts.count == 2 {
            let type = commaParts[0].trimmed
            let payload = commaParts[1].trimmed
            if let type = type.nonEmpty {
                return (type, payload.nonEmpty)
            }
        }

        return (raw, nil)
    }

    func connectionTimeOnly(_ input: String?) -> String {
        let full = ValueFormatter.dateTimeFromISO(input)
        guard full != "--" else { return full }
        return full.split(separator: " ").last.map(String.init) ?? full
    }

    func connectionVisual(for conn: ConnectionSummary) -> (symbol: String, color: Color) {
        let host = conn.metadata?.host?.lowercased() ?? ""
        let network = conn.metadata?.network?.lowercased() ?? ""

        if host.contains("google") || host.contains("gstatic") {
            return ("shield.fill", nativePurple.opacity(T.Opacity.solid))
        }
        if host.contains("icloud") || host.contains("apple") {
            return ("icloud.fill", nativeInfo.opacity(T.Opacity.solid))
        }
        if host.contains("github") {
            return ("terminal.fill", nativeIndigo.opacity(T.Opacity.solid))
        }
        if host.contains("twitter") || host.contains("x.com") {
            return ("lock.fill", nativePositive.opacity(T.Opacity.solid))
        }
        if host.contains("amazon") {
            return ("cart.fill", nativeWarning.opacity(T.Opacity.solid))
        }
        if network.contains("udp") {
            return ("dot.radiowaves.left.and.right", nativeTeal.opacity(T.Opacity.solid))
        }
        if network.contains("tcp") {
            return ("network", nativeInfo.opacity(T.Opacity.solid))
        }
        return ("globe", nativeSecondaryLabel)
    }

    nonisolated static func connectionSearchText(for conn: ConnectionSummary) -> String {
        let host = conn.metadata?.host ?? ""
        let destinationIP = conn.metadata?.destinationIP ?? ""
        let sourceIP = conn.metadata?.sourceIP ?? ""
        let network = conn.metadata?.network ?? ""
        let id = conn.id
        let rule = conn.rule ?? ""
        let rulePayload = conn.rulePayload ?? ""
        let chains = (conn.chains ?? []).compactMap(\.trimmedNonEmpty).reversed().joined(separator: " > ")
        let start = conn.start ?? ""
        let process = conn.metadata?.process ?? ""
        let processPath = conn.metadata?.processPath ?? ""
        let sniffHost = conn.metadata?.sniffHost ?? ""
        let ports = "\(conn.metadata?.sourcePort ?? "") \(conn.metadata?.destinationPort ?? "")"
        return "\(host) \(destinationIP) \(sourceIP) \(network) \(id) \(rule) \(rulePayload) \(chains) \(start) \(process) \(processPath) \(sniffHost) \(ports)"
    }
}
