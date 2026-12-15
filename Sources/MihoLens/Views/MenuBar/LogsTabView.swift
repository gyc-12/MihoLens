import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

private struct LogFilterGroupConfiguration<Item: Hashable> {
    let symbol: String
    let allTitle: String
    let allSelected: Bool
    let selectAll: () -> Void
    let items: [Item]
    let itemTitle: (Item) -> String
    let itemSelected: (Item) -> Bool
    let toggleItem: (Item) -> Void
}

struct LogsTabView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @EnvironmentObject var logsStore: LogsStore
    @StateObject private var viewModel = LogsViewModel()
    @State private var confirmClearAll = false
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        let logs = self.viewModel.visibleLogs
        let totalSource = self.viewModel.pausedTotalCount ?? self.logsStore.errorLogs.count

        return LazyVStack(alignment: .leading, spacing: T.space8, pinnedViews: [.sectionHeaders]) {
            Section {
                if logs.isEmpty {
                    if self.viewModel.hasActiveFilters, totalSource > 0 {
                        self.emptyFilterCard(
                            self.tr("ui.empty.logs.no_match"),
                            resetTitle: self.tr("ui.action.reset_filters"))
                        {
                            self.viewModel.resetFilters()
                        }
                    } else {
                        emptyCard(self.tr("ui.empty.logs"))
                    }
                } else {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        SeparatedForEach(data: logs, id: \.id, separator: nativeSeparator.opacity(0.4)) { log in
                            self.logEntryRow(log).padding(.horizontal, T.space6).padding(.vertical, T.space8)
                        }
                    }
                    .appSectionCard(padding: T.space4)
                }
            } header: {
                self.logsControlCard(filteredCount: self.viewModel.matchingLogs.count, totalCount: totalSource)
            }
        }
        .onAppear { self.refreshData() }
        .onChange(of: self.logsStore.errorLogs) { _ in self.refreshData() }
        .onChange(of: self.appViewModel.uiLanguage) { _ in self.refreshData() }
        .onChange(of: self.viewModel.selectedSources) { _ in self.refreshData() }
        .onChange(of: self.viewModel.selectedLevels) { _ in self.refreshData() }
        .onChange(of: self.viewModel.searchText) { _ in self.refreshData() }
        .onChange(of: self.viewModel.isPaused) { _ in self.refreshData() }
        .onChange(of: self.appViewModel.searchFocusRequestID) { _ in
            self.isSearchFocused = true
        }
        .alert(self.tr("ui.logs.clear_confirm_title"), isPresented: self.$confirmClearAll) {
            Button(self.tr("ui.action.cancel"), role: .cancel) {}
            Button(self.tr("ui.action.clear_all_logs"), role: .destructive) {
                self.viewModel.clearPausedSnapshot()
                self.appViewModel.clearAllLogs()
                self.refreshData()
            }
        } message: {
            Text(self.tr("ui.logs.clear_confirm_message", self.logsStore.errorLogs.count))
        }
    }

    private func refreshData() {
        self.viewModel.updateVisibleLogs(
            from: self.logsStore.errorLogs,
            language: self.appViewModel.uiLanguage,
            searchTextContent: { log in self.logSearchTextContent(for: log) },
            normalizedLevel: { level in self.normalizedLogLevel(level) },
            levelFilter: { level in self.logLevelFilter(level) })
    }

    func logsControlCard(filteredCount: Int, totalCount: Int) -> some View {
        self.tabControlCard {
            HStack(spacing: T.space6) {
                self.logsSourceFilterButtons

                Spacer(minLength: 0)

                self.coreLogLevelMenu

                self.fractionSummaryBadge(current: filteredCount, total: totalCount)
            }
            if filteredCount > LogsViewModel.displayLimit {
                Text(self.tr("ui.logs.display_limit", LogsViewModel.displayLimit, filteredCount))
                    .font(.app(size: T.FontSize.caption))
                    .foregroundStyle(self.nativeSecondaryLabel)
            }
            self.logsSecondaryControlRow
            if self.viewModel.isPaused {
                HStack(spacing: T.space6) {
                    Image(systemName: "pause.circle.fill")
                        .font(.app(size: T.FontSize.caption, weight: .semibold))
                        .foregroundStyle(self.nativeWarning)
                    Text(self.tr("ui.action.paused_banner"))
                        .font(.app(size: T.FontSize.caption, weight: .medium))
                        .foregroundStyle(self.nativeSecondaryLabel)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button(self.tr("ui.action.resume")) {
                        self.viewModel.togglePause(currentLogs: self.logsStore.errorLogs)
                    }
                    .buttonStyle(.link)
                    .font(.app(size: T.FontSize.caption, weight: .semibold))
                }
                .padding(.horizontal, T.space8)
                .padding(.vertical, T.space4)
                .background(self.nativeWarning.opacity(0.09), in: RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous))
            }
            self.filterTextField(
                self.tr("ui.placeholder.search_logs"),
                text: self.$viewModel.searchText,
                focus: self.$isSearchFocused)
        }
    }

    var logsSecondaryControlRow: some View {
        let isFiltered = self.viewModel.hasActiveFilters
        let copyLabel = isFiltered
            ? self.tr("ui.action.copy_filtered_logs", self.viewModel.matchingLogs.count)
            : self.tr("ui.action.copy_all_logs")
        let copyDisabled = self.viewModel.matchingLogs.isEmpty

        return HStack(spacing: T.space6) {
            self.logsLevelFilterButtons

            Spacer(minLength: 0)

            self.compactIconButton(
                symbol: self.viewModel.isPaused ? "play.fill" : "pause.fill",
                label: self.tr(self.viewModel.isPaused ? "ui.action.resume_refresh" : "ui.action.pause_refresh"),
                tint: (self.viewModel.isPaused ? self.nativeWarning : self.nativeInfo).opacity(T.Opacity.solid),
                baseTint: self.viewModel.isPaused ? self.nativeWarning.opacity(T.Opacity.solid) : self.nativeSecondaryLabel,
                size: T.compactRowHeight,
                fontSize: T.FontSize.caption)
            {
                self.viewModel.togglePause(currentLogs: self.logsStore.errorLogs)
            }

            self.compactTopIcon(
                "doc.on.doc",
                label: copyLabel,
                toneOverride: nativeSecondaryLabel)
            {
                if isFiltered || self.viewModel.isPaused {
                    self.appViewModel.copyLogs(self.viewModel.matchingLogs, filtered: isFiltered)
                } else {
                    self.appViewModel.copyAllLogs()
                }
            }
            .help(copyLabel)
            .disabled(copyDisabled)

            self.compactTopIcon(
                "trash",
                label: self.tr("ui.action.clear_all_logs"),
                role: .destructive,
                warning: true)
            {
                self.confirmClearAll = true
            }
            .help(self.tr("ui.action.clear_all_logs"))
            .disabled(self.logsStore.errorLogs.isEmpty)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var logsSourceFilterButtons: some View {
        self.logFilterGroup(.init(
            symbol: "line.3.horizontal.decrease.circle",
            allTitle: self.tr("ui.log_source.all"),
            allSelected: self.viewModel.selectedSources.isEmpty,
            selectAll: { self.viewModel.selectedSources = [] },
            items: AppLogSource.allCases,
            itemTitle: { self.logSourcePresentation($0).label },
            itemSelected: { self.viewModel.selectedSources.contains($0) },
            toggleItem: { self.viewModel.toggleSource($0) }))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    var coreLogLevelMenu: some View {
        let current = ConfigLogLevel(rawValue: self.appViewModel.stringValue(for: .logLevel)) ?? .info
        return Menu {
            ForEach(ConfigLogLevel.allCases, id: \.rawValue) { level in
                Button {
                    Task { await self.appViewModel.applyEditableCoreSetting(.logLevel, to: level.rawValue) }
                } label: {
                    if current == level {
                        Label(level.rawValue, systemImage: "checkmark")
                    } else {
                        Text(level.rawValue)
                    }
                }
            }
        } label: {
            HStack(spacing: T.space2) {
                Image(systemName: "text.alignleft")
                Text(current.rawValue)
                Image(systemName: "chevron.down")
                    .font(.app(size: T.FontSize.statusBar - 2, weight: .semibold))
                    .foregroundStyle(nativeTertiaryLabel)
            }
            .font(.app(size: T.FontSize.caption, weight: .medium))
            .foregroundStyle(nativeSecondaryLabel)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, T.space6)
            .padding(.vertical, T.space2)
            .background(self.nativeBadgeCapsule())
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(!self.appViewModel.canEditCoreFlags)
        .help(self.tr("ui.settings.log_level"))
    }

    var logsLevelFilterButtons: some View {
        self.logFilterGroup(.init(
            symbol: "slider.horizontal.3",
            allTitle: self.tr("ui.log_filter.all"),
            allSelected: self.viewModel.selectedLevels.isEmpty,
            selectAll: { self.viewModel.selectedLevels = [] },
            items: LogLevelFilter.allCases,
            itemTitle: { self.tr($0.titleKey) },
            itemSelected: { self.viewModel.selectedLevels.contains($0) },
            toggleItem: { self.viewModel.toggleLevel($0) }))
    }

    private func logFilterGroup(
        _ configuration: LogFilterGroupConfiguration<some Hashable>) -> some View
    {
        HStack(spacing: T.space2) {
            Image(systemName: configuration.symbol)
                .font(.app(size: T.FontSize.caption, weight: .semibold))
                .foregroundStyle(nativeTertiaryLabel)

            self.filterChip(
                title: configuration.allTitle,
                selected: configuration.allSelected,
                action: configuration.selectAll)

            ForEach(configuration.items, id: \.self) { item in
                self.filterChip(
                    title: configuration.itemTitle(item),
                    selected: configuration.itemSelected(item),
                    action: { configuration.toggleItem(item) })
            }
        }
    }

    func logEntryRow(_ log: AppErrorLogEntry) -> some View {
        let level = self.normalizedLogLevel(log.level)
        let sourceInfo = self.logSourcePresentation(log.source)
        let levelInfo = self.logLevelPresentation(level)
        let parsed = self.parseLogMessage(log.message)
        let tone = levelInfo.color
        let symbol = levelInfo.symbol

        return HStack(alignment: .center, spacing: T.space6) {
            Image(systemName: symbol)
                .font(.app(size: T.FontSize.caption, weight: .semibold))
                .foregroundStyle(tone)
                .frame(width: T.rowLeadingIcon, height: T.rowLeadingIcon)

            VStack(alignment: .leading, spacing: T.space2) {
                HStack(spacing: T.space4) {
                    SemanticTag(text: sourceInfo.label, tint: sourceInfo.color, monospaced: false)
                    SemanticTag(text: levelInfo.label, tint: tone, monospaced: false)
                    if let protocolTag = parsed.protocolTag {
                        SemanticTag(text: protocolTag.trimmingCharacters(in: CharacterSet(charactersIn: "[]")), tint: parsed.protocolColor)
                    }
                    Spacer(minLength: 0)
                    Text(ValueFormatter.dateTime(log.timestamp))
                        .font(.appMono(size: T.FontSize.micro)).foregroundStyle(.secondary).lineLimit(1)
                }

                Text(parsed.mainText)
                    .font(.appMono(size: T.FontSize.subheadline))
                    .foregroundStyle(nativePrimaryLabel)
                    .fixedSize(horizontal: false, vertical: true)

                if let detailText = parsed.detailText {
                    Text(detailText)
                        .font(.appMono(size: T.FontSize.caption))
                        .foregroundStyle(nativeSecondaryLabel)
                        .lineLimit(2)
                        .padding(.leading, T.space6)
                        .overlay(alignment: .leading) {
                            Rectangle()
                                .fill(tone.opacity(T.Opacity.tint))
                                .frame(width: T.space1)
                        }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .nativeContextMenu {
            let model = self.appViewModel
            let targets = log.source == .mihomo ? QuickRuleTarget.from(log: log.message) : []
            return QuickRuleContextMenu.menuItems(targets: targets, appViewModel: model) + [
                .separator,
                .action(model.tr("ui.action.copy_log_message"), symbol: "doc.on.doc") { model.copyLogMessage(log) },
                .action(model.tr("ui.action.copy_log_entry"), symbol: "doc.plaintext") { model.copyLogEntry(log) },
            ]
        }
    }

    func normalizedLogLevel(_ raw: String) -> String {
        let lower = raw.trimmed.lowercased()
        if lower.contains("error") || lower.contains("err") {
            return "ERROR"
        }
        if lower.contains("warn") {
            return "WARNING"
        }
        return "INFO"
    }

    func logSourcePresentation(_ source: AppLogSource) -> (label: String, color: Color) {
        switch source {
        case .miholens:
            (self.tr("ui.log_source.miholens"), nativeSecondaryLabel)
        case .mihomo:
            (self.tr("ui.log_source.mihomo"), nativeAccent.opacity(T.Opacity.solid))
        }
    }

    func logLevelPresentation(_ normalizedLevel: String)
        -> (filter: LogLevelFilter, label: String, color: Color, symbol: String)
    {
        let filter = self.logLevelFilter(normalizedLevel)
        switch filter {
        case .error:
            return (
                LogLevelFilter.error,
                self.tr("ui.log_filter.error"),
                nativeCritical.opacity(T.Opacity.solid),
                "exclamationmark.octagon.fill")
        case .warning:
            return (
                LogLevelFilter.warning,
                self.tr("ui.log_filter.warning"),
                nativeWarning.opacity(T.Opacity.solid),
                "exclamationmark.triangle.fill")
        case .info:
            return (
                LogLevelFilter.info,
                self.tr("ui.log_filter.info"),
                nativeAccent.opacity(T.Opacity.solid),
                "info.circle.fill")
        }
    }

    func logLevelFilter(_ normalizedLevel: String) -> LogLevelFilter {
        switch normalizedLevel {
        case "ERROR":
            .error
        case "WARNING":
            .warning
        default:
            .info
        }
    }

    func parseLogMessage(_ raw: String)
    -> (protocolTag: String?, protocolColor: Color, mainText: String, detailText: String?) {
        var message = raw.trimmed
        if message.isEmpty {
            return (nil, nativeSecondaryLabel, self.tr("ui.common.na"), nil)
        }

        if let extracted = firstRegexCapture(in: message, regex: CachedLogRegex.msgField), !extracted.isEmpty {
            message = extracted
        }

        var detailText: String?
        if let trailingBracket = firstRegexCapture(in: message, regex: CachedLogRegex.trailingBracket) {
            detailText = trailingBracket
            message = message.replacingOccurrences(of: trailingBracket, with: "").trimmed
        }

        var protocolTag: String?
        var protocolColor = nativeAccent.opacity(T.Opacity.solid)
        if let tag = firstRegexCapture(in: message, regex: CachedLogRegex.protocolTag) {
            protocolTag = tag
            message = message.replacingOccurrences(of: tag, with: "").trimmed

            let upper = tag.uppercased()
            if upper.contains("UDP") {
                protocolColor = nativeWarning.opacity(T.Opacity.solid)
            }
            if upper.contains("DNS") {
                protocolColor = nativePositive.opacity(T.Opacity.solid)
            }
            if upper.contains("HTTP") {
                protocolColor = nativeAccent.opacity(T.Opacity.solid)
            }
        }

        if message.isEmpty {
            message = raw.trimmed
        }
        return (protocolTag, protocolColor, message, detailText)
    }

    func firstRegexCapture(in text: String, regex: NSRegularExpression?) -> String? {
        guard let regex else { return nil }
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        guard let match = regex.firstMatch(in: text, options: [], range: range), match.numberOfRanges > 1 else {
            return nil
        }
        let captureRange = match.range(at: 1)
        guard captureRange.location != NSNotFound else { return nil }
        return nsText.substring(with: captureRange)
    }

    func logSearchTextContent(for log: AppErrorLogEntry) -> String {
        let source = self.logSourcePresentation(log.source).label
        let level = self.normalizedLogLevel(log.level)
        let time = ValueFormatter.dateTime(log.timestamp)
        let message = log.message
        return "\(source) \(level) \(time) \(message)"
    }
}

private enum CachedLogRegex {
    static let msgField = try? NSRegularExpression(pattern: #"msg="([^"]+)""#, options: [])
    static let trailingBracket = try? NSRegularExpression(pattern: #"(?:\s|^)(\[[^\[\]]+\])\s*$"#, options: [])
    static let protocolTag = try? NSRegularExpression(pattern: #"(\[(?:TCP|UDP|DNS|HTTP|HTTPS)\])"#, options: [])
}
