import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

enum RulesSourceFilter: CaseIterable, Identifiable {
    case all, custom

    var id: Self { self }
    var titleKey: String { self == .all ? "ui.native_rule.all" : "ui.native_rule.custom_short" }
}

extension CompactMenuItem {
    @MainActor
    static func ruleActions(
        model: AppViewModel,
        groupByPolicy: Binding<Bool>,
        sortByHits: Binding<Bool>,
        refresh: @escaping @MainActor () -> Void) -> [Self]
    {
        [
            .action(model.tr("ui.app_rule.title"), isDisabled: !model.canEditApplicationRules, symbol: "app.badge") {
                Task { await model.openApplicationRuleEditor() }
            },
            .separator,
            .toggle(model.tr("ui.rules.group.toggle"), isOn: groupByPolicy.wrappedValue) { groupByPolicy.wrappedValue = $0 },
            .toggle(model.tr("ui.diagnostics.sort_hits"), isOn: sortByHits.wrappedValue) { sortByHits.wrappedValue = $0 },
            .separator,
            .action(model.tr("ui.rules.refresh"), isDisabled: model.proxyStore.isRuleProvidersRefreshing,
                    symbol: "arrow.clockwise", handler: refresh),
            .action(model.tr("ui.diagnostics.update_rule_providers"),
                    isDisabled: !model.isRuntimeRunning || model.proxyStore.isRuleProvidersRefreshing,
                    symbol: "arrow.triangle.2.circlepath") {
                Task { await model.refreshRuleProviders() }
            },
        ]
    }
}

struct RulesTabView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @EnvironmentObject var proxyStore: ProxyStore
    @StateObject private var viewModel = RulesViewModel()
    @AppStorage("miholens.rules.group_by_policy.v1") private var storedGroupByPolicy = false
    @State private var groupExpansion = RulesGroupExpansionState()
    @FocusState private var isSearchFocused: Bool

    private struct SearchScope: Equatable {
        let controller: UUID
        let profile: String
        let documentRevision: UInt64
        let runtimeRevision: UInt64
        let navigationIDs: Set<String>
        let language: AppLanguage
    }

    private var searchScope: SearchScope {
        SearchScope(controller: self.appViewModel.controllerSessionID, profile: self.appViewModel.selectedConfigName,
                    documentRevision: self.appViewModel.nativeRuleDocumentRevision, runtimeRevision: self.proxyStore.ruleItemsRevision,
                    navigationIDs: self.appViewModel.ruleNavigationIDs, language: self.appViewModel.uiLanguage)
    }

    private var hasActiveFilters: Bool {
        self.viewModel.hasActiveFilters || !self.appViewModel.ruleNavigationIDs.isEmpty
    }

    private var runtimeNavigation: Bool {
        !self.appViewModel.isRemoteTarget && self.appViewModel.ruleNavigationIDs.contains { $0.hasPrefix("runtime:") }
    }

    // All native rows have the same actions; remote and runtime rows stay read-only.
    private var showsDeleteColumn: Bool {
        !self.appViewModel.isRemoteTarget && !self.runtimeNavigation && self.viewModel.output.hasEditableRows
    }
    private var targetWidth: CGFloat { self.showsDeleteColumn ? 120 : 132 }
    private var policyWidth: CGFloat { self.showsDeleteColumn ? 78 : 90 }

    private var sourceItems: [RuleItem] {
        let ids = self.appViewModel.ruleNavigationIDs
        if !ids.isEmpty, self.proxyStore.ruleItems.contains(where: { ids.contains($0.id) }) {
            return self.proxyStore.ruleItems
        }
        return self.appViewModel.displayedRuleItems
    }

    var body: some View {
        let output = self.viewModel.output
        let visibleRules = output.rules
        let providerLookup = output.providerLookup
        let sourceItems = self.sourceItems
        let sourceCount = sourceItems.count
        let showsEditColumn = !self.appViewModel.isRemoteTarget
            && !self.runtimeNavigation && sourceItems.contains { $0.nativeEntry != nil }
        let matchesRuntime = self.appViewModel.nativeRulesMatchRuntime
        let displayedRulesEmpty = visibleRules.isEmpty && self.appViewModel.displayedRuleItems.isEmpty

        return LazyVStack(alignment: .leading, spacing: T.space8, pinnedViews: [.sectionHeaders]) {
            self.rulesSummary(sourceCount: sourceCount, matchesRuntime: matchesRuntime)
            Section {
                Group {
                    if visibleRules.isEmpty {
                        self.rulesEmptyState(displayedRulesEmpty: displayedRulesEmpty)
                    } else if self.viewModel.groupByPolicy {
                        self.groupedRulesList(groups: output.groups, providerLookup: providerLookup)
                    } else {
                        self.flatRulesList(visibleRules: visibleRules, providerLookup: providerLookup)
                    }
                }
                .appSectionCard(padding: T.space4)
            } header: {
                self.rulesToolbar(sourceCount: sourceCount, showsEditColumn: showsEditColumn)
            }
        }
        .onAppear {
            self.viewModel.groupByPolicy = self.storedGroupByPolicy
            if !self.appViewModel.ruleNavigationIDs.isEmpty { self.resetNavigationFilters() }
            self.appViewModel.scheduleNativeSnapshot()
            self.refreshData()
        }
        .onDisappear { self.viewModel.cancelSearch() }
        .onChange(of: self.appViewModel.selectedConfigName) { _ in
            self.viewModel.cancelSearch(clearRows: true)
            self.appViewModel.scheduleNativeSnapshot()
            self.refreshData()
        }
        .onChange(of: self.appViewModel.controllerSessionID) { _ in
            self.viewModel.cancelSearch(clearRows: true)
            self.refreshData()
        }
        .onChange(of: self.appViewModel.uiLanguage) { _ in self.refreshData() }
        .onChange(of: self.viewModel.customOnly) { _ in self.groupExpansion.resetFilterOverrides(); self.refreshData() }
        .onChange(of: self.appViewModel.nativeRulesPresentationCache?.key) { _ in self.refreshData() }
        .onChange(of: self.proxyStore.ruleProviders) { _ in self.refreshData() }
        .onChange(of: self.viewModel.filterText) { _ in self.groupExpansion.resetFilterOverrides(); self.refreshData() }
        .onChange(of: self.viewModel.typeFilter) { _ in self.groupExpansion.resetFilterOverrides(); self.refreshData() }
        .onChange(of: self.viewModel.policyFilter) { _ in self.groupExpansion.resetFilterOverrides(); self.refreshData() }
        .onChange(of: self.viewModel.groupByPolicy) { _ in self.refreshData() }
        .onChange(of: self.viewModel.sortByHits) { _ in self.refreshData() }
        .onChange(of: self.appViewModel.ruleNavigationIDs) { _ in
            self.groupExpansion.resetFilterOverrides()
            if !self.appViewModel.ruleNavigationIDs.isEmpty { self.resetNavigationFilters() }
            self.refreshData()
        }
        .onChange(of: self.appViewModel.searchFocusRequestID) { _ in
            self.isSearchFocused = true
        }
    }

    private func rulesSummary(sourceCount: Int, matchesRuntime: Bool) -> some View {
        VStack(alignment: .leading, spacing: T.space6) {
            HStack(spacing: T.space6) {
                self.rulesStat(title: self.tr("ui.rule.stats.rules"), value: sourceCount)
                Button { self.appViewModel.openRuleLibrary() } label: {
                    HStack(spacing: T.space2) {
                        self.rulesStat(title: self.tr("ui.rule.stats.sets"), value: self.appViewModel.ruleListSources.count)
                        Image(systemName: "chevron.right")
                            .font(.app(size: T.FontSize.micro, weight: .semibold)).foregroundStyle(self.nativeAccent)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(self.appViewModel.ruleListSources.isEmpty)
                .accessibilityLabel(self.tr("ui.rule_list.title")).help(self.tr("ui.rule_list.title"))
                Spacer(minLength: 0)
                if self.proxyStore.isRuleProvidersRefreshing { ProgressView().controlSize(.mini) }
                Button(self.tr("ui.domain_route.short")) { self.appViewModel.openDomainRouteTest() }
                    .appBorderedButtonStyle().controlSize(.small).fixedSize()
                    .accessibilityLabel(self.tr("ui.domain_route.open")).help(self.tr("ui.domain_route.open"))
                Menu(self.tr("ui.action.add")) {
                    Button(self.tr("ui.native_rule.quick")) { self.appViewModel.openQuickRuleEditor() }
                    Button(self.tr("ui.native_rule.add")) { self.appViewModel.openNativeRuleInsertion() }
                        .disabled(self.appViewModel.nativeRuleDocument == nil)
                }
                .appBorderedButtonStyle().controlSize(.small).fixedSize()
                .accessibilityLabel(self.tr("ui.quick_rule.add")).help(self.tr("ui.quick_rule.add"))
                .disabled(!self.appViewModel.canEditQuickRules || self.runtimeNavigation)
                self.compactIconMenu(
                    symbol: "ellipsis.circle",
                    label: self.tr("ui.rules.options"),
                    items: CompactMenuItem.ruleActions(
                        model: self.appViewModel,
                        groupByPolicy: self.groupByPolicyBinding,
                        sortByHits: self.$viewModel.sortByHits,
                        refresh: self.refreshRules))
            }
            if self.runtimeNavigation {
                SheetNote(text: self.tr("ui.diagnostics.runtime_only_rules"))
            } else if !self.appViewModel.isRemoteTarget {
                HStack(spacing: T.space6) {
                    Text(self.appViewModel.selectedConfigName).lineLimit(1).truncationMode(.middle)
                    SemanticTag(text: self.tr(matchesRuntime ? "ui.native_rule.active" : "ui.native_rule.file_only"),
                                tint: matchesRuntime ? self.nativeTeal : self.nativeSecondaryLabel, monospaced: false)
                        .fixedSize()
                    Spacer(minLength: 0)
                }
                .font(.app(size: T.FontSize.caption)).foregroundStyle(.secondary)
                if let message = self.appViewModel.nativeRuleDocumentError ?? self.appViewModel.nativeRuleSaveNotice {
                    SheetNote(text: message)
                }
            }
            if !self.appViewModel.ruleNavigationIDs.isEmpty {
                HStack {
                    Text(self.tr("ui.diagnostics.navigation_candidates", self.viewModel.output.rules.count))
                    Spacer(minLength: 0)
                    Button(self.tr("ui.diagnostics.clear_navigation")) { self.appViewModel.ruleNavigationIDs = [] }
                }
                .font(.app(size: T.FontSize.caption))
            }
        }
        .padding(.horizontal, T.space4)
    }

    private var groupByPolicyBinding: Binding<Bool> {
        Binding(get: { self.viewModel.groupByPolicy }, set: {
            self.viewModel.groupByPolicy = $0
            self.storedGroupByPolicy = $0
        })
    }

    private func refreshRules() {
        let model = self.appViewModel
        model.scheduleNativeSnapshot()
        guard model.isRuntimeRunning else { return }
        Task { await model.refreshProvidersAndRules(includeProxyProviders: false) }
    }

    private func rulesToolbar(sourceCount: Int, showsEditColumn: Bool) -> some View {
        let showsPolicyColumn = !self.viewModel.groupByPolicy || showsEditColumn

        return self.tabControlCard {
            self.rulesFilterControls(sourceCount: sourceCount)
            Divider().opacity(0.45)
            HStack(spacing: 0) {
                Color.clear.frame(width: 22)
                Text(self.tr("ui.rules.column.target_type"))
                    .frame(width: showsPolicyColumn ? self.targetWidth : self.targetWidth + self.policyWidth + T.space6, alignment: .leading)
                    .padding(.trailing, T.space6)
                if showsPolicyColumn {
                    Text(self.tr("ui.rules.column.policy")).frame(width: self.policyWidth, alignment: .leading)
                }
                Text(self.tr("ui.diagnostics.hits_column")).frame(maxWidth: .infinity, alignment: .trailing)
                if showsEditColumn {
                    Color.clear.frame(width: T.compactRowHeight + T.space2)
                    if self.showsDeleteColumn { Color.clear.frame(width: T.compactRowHeight) }
                }
            }
            .font(.app(size: T.FontSize.caption, weight: .medium)).foregroundStyle(.secondary)
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(nativeSeparator.opacity(0.45))
            .frame(height: T.stroke)
    }

    private func refreshData() {
        if self.appViewModel.isRemoteTarget { self.viewModel.customOnly = false }
        let items = self.sourceItems
        let scope = self.searchScope
        self.viewModel.scheduleVisibleRules(
            items: scope.navigationIDs.isEmpty ? items : items.filter { scope.navigationIDs.contains($0.id) },
            providers: self.proxyStore.ruleProviders, source: self.searchSource,
            customLabel: self.tr("ui.native_rule.custom_short")
        ) { self.searchScope == scope }
    }

    private var searchSource: String {
        if appViewModel.isRemoteTarget || runtimeNavigation { return tr("ui.native_rule.runtime_source") }
        let name = appViewModel.selectedConfigName
        let type = appViewModel.remoteConfigSubscriptions[name] == nil ? "ui.native_rule.local_source" : "ui.native_rule.subscription_source"
        return name + " " + tr(type)
    }

    private func resetNavigationFilters() {
        self.viewModel.filterText = ""
        self.viewModel.typeFilter = .all
        self.viewModel.policyFilter = .all
        self.viewModel.customOnly = false
        self.viewModel.groupByPolicy = false
    }

    private func rulesFilterControls(sourceCount: Int) -> some View {
        VStack(alignment: .leading, spacing: T.space8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: T.space4) {
                    ForEach(RulesTypeFilter.allCases) { filter in
                        self.ruleTypeChip(filter)
                    }
                }
                .background { PanelScrollIndicatorGuard() }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: T.space6) {
                self.rulesPolicyMenu
                if !self.appViewModel.isRemoteTarget && !self.runtimeNavigation {
                    self.rulesSourceMenu
                }
                Spacer(minLength: 0)
                self.fractionSummaryBadge(
                    current: self.viewModel.output.rules.count,
                    total: sourceCount)
                    .fixedSize()
            }

            self.filterTextField(
                self.tr("ui.placeholder.filter_rule"),
                text: self.$viewModel.filterText,
                focus: self.$isSearchFocused)
        }
    }

    func ruleTypeChip(_ filter: RulesTypeFilter) -> some View {
        self.filterChip(
            title: self.tr(filter.titleKey),
            count: self.viewModel.output.typeCounts[filter] ?? 0,
            selected: self.viewModel.typeFilter == filter)
        {
            self.viewModel.typeFilter = filter
        }
    }

    var rulesPolicyMenu: some View {
        self.compactSelectionMenu(.init(
            selection: self.viewModel.policyFilter,
            options: self.viewModel.output.policyOptions,
            symbol: "arrow.triangle.branch",
            helpText: self.tr("ui.rules.filter.policy"),
            optionTitle: { $0.isAll ? self.tr("ui.rules.policy.all") : $0.name },
            onSelect: { self.viewModel.policyFilter = $0 }))
    }

    var rulesSourceMenu: some View {
        self.compactSelectionMenu(.init(
            selection: self.viewModel.customOnly ? RulesSourceFilter.custom : .all,
            options: RulesSourceFilter.allCases,
            symbol: "star",
            helpText: self.tr("ui.native_rule.source"),
            optionTitle: { self.tr($0.titleKey) },
            onSelect: { self.viewModel.customOnly = $0 == .custom }))
    }

    @ViewBuilder
    func rulesEmptyState(displayedRulesEmpty: Bool) -> some View {
        if displayedRulesEmpty {
            AppEmptyState(
                symbol: "arrow.triangle.branch",
                title: self.tr("ui.empty.rules"),
                message: self.tr(self.appViewModel.isRemoteTarget ? "ui.empty.hint.rules_remote" : "ui.empty.hint.rules"),
                action: self.appViewModel.isRemoteTarget ? nil
                    : EmptyStateAction(title: self.tr("ui.quick_rule.add"), isDisabled: !self.appViewModel.canEditQuickRules) {
                        self.appViewModel.openQuickRuleEditor()
                    })
        } else {
            AppEmptyState(
                symbol: "line.3.horizontal.decrease.circle",
                title: self.tr("ui.empty.rules.no_match"),
                action: self.hasActiveFilters
                    ? EmptyStateAction(title: self.tr("ui.action.reset_filters"), prominent: false) {
                        self.viewModel.resetFilters()
                        self.appViewModel.ruleNavigationIDs = []
                    } : nil)
        }
    }

    func flatRulesList(visibleRules: [RuleItem], providerLookup: [String: ProviderDetail]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(visibleRules.enumerated()), id: \.element.id) { index, rule in
                self.rulesRow(rule: rule, providerLookup: providerLookup)

                if index < visibleRules.count - 1 {
                    self.hairline
                }
            }
        }
    }

    func groupedRulesList(groups: [RuleGroup], providerLookup: [String: ProviderDetail]) -> some View {
        let isFiltering = self.hasActiveFilters
        return LazyVStack(spacing: 0) {
            ForEach(groups) { group in
                self.policyGroupHeader(group, isFiltering: isFiltering)

                self.hairline

                if self.groupExpansion.isExpanded(group.policy, isFiltering: isFiltering) {
                    ForEach(group.rules) { rule in
                        self.rulesRow(
                            rule: rule,
                            providerLookup: providerLookup,
                            showsPolicy: false)

                        self.hairline
                    }
                }
            }
        }
    }

    func policyGroupHeader(_ group: RuleGroup, isFiltering: Bool) -> some View {
        let expanded = self.groupExpansion.isExpanded(group.policy, isFiltering: isFiltering)
        let name = group.policy.trimmedNonEmpty ?? self.tr("ui.common.na")

        return RuleHoverRow { hovered in
            Button {
                self.groupExpansion.toggle(group.policy, isFiltering: isFiltering)
            } label: {
                HStack(spacing: 0) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.app(size: T.FontSize.caption, weight: .bold))
                        .foregroundStyle(hovered ? nativePrimaryLabel : nativeSecondaryLabel)
                        .frame(width: 24, alignment: .leading)

                    Text(name)
                        .font(.app(size: T.FontSize.body, weight: .semibold))
                        .foregroundStyle(nativePrimaryLabel)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: T.space4)

                    Text("\(group.rules.count)")
                        .font(.app(size: T.FontSize.caption, weight: .bold))
                        .foregroundStyle(nativeSecondaryLabel)
                        .padding(.horizontal, T.space6)
                        .padding(.vertical, T.space1)
                        .background(nativeBadgeCapsule())
                }
                .padding(.horizontal, T.space4)
                .frame(height: T.rowHeight)
                .background(nativeHoverRowBackground(hovered))
            }
            .buttonStyle(.plain)
        }
    }

    func rulesStat(title: String, value: Int) -> some View {
        HStack(spacing: T.space4) {
            Text(title)
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(nativeSecondaryLabel)
            Text("\(value)")
                .font(.app(size: T.FontSize.body, weight: .bold))
                .foregroundStyle(nativePrimaryLabel)
        }
        .lineLimit(1).fixedSize()
    }

    func rulesRow(
        rule: RuleItem,
        providerLookup: [String: ProviderDetail],
        showsPolicy: Bool = true) -> some View
    {
        let displaysPolicy = showsPolicy || rule.nativeEntry != nil
        let revision = self.appViewModel.nativeRuleDocumentRevision
        let typeText = (rule.type.trimmedNonEmpty ?? self.tr("ui.common.na")).uppercased()
        let targetText = rule.payload.trimmedNonEmpty ?? self.tr("ui.common.na")
        let policyText = rule.proxy.trimmedNonEmpty ?? self.tr("ui.common.na")
        let iconSpec = self.ruleTypeIcon(for: typeText)
        let badge = self.rulePolicyBadge(for: policyText)
        let stats = self.ruleStats(payload: targetText, providerLookup: providerLookup)

        return RuleHoverRow { hovered in
            HStack(spacing: 0) {
                Image(systemName: iconSpec.symbol)
                    .font(.app(size: T.FontSize.body, weight: .medium))
                    .foregroundStyle(iconSpec.color)
                    .frame(width: 24, alignment: .leading)

                VStack(alignment: .leading, spacing: T.space1) {
                    Text(targetText)
                        .font(.appMono(size: T.FontSize.callout, weight: .medium))
                        .foregroundStyle(nativePrimaryLabel)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: T.space4) {
                        if let entry = rule.nativeEntry {
                            Text("#\(entry.index + 1)").font(.appMono(size: T.FontSize.micro)).foregroundStyle(.secondary)
                            if entry.isCustom {
                                Image(systemName: "star.fill").font(.app(size: T.FontSize.micro)).foregroundStyle(self.nativeTeal)
                                    .help(self.tr("ui.native_rule.custom_short"))
                            }
                        }
                        SemanticTag(text: typeText, tint: iconSpec.color)
                    }
                }
                .frame(width: displaysPolicy ? self.targetWidth : self.targetWidth + self.policyWidth + T.space6, alignment: .leading)
                .padding(.trailing, T.space6)

                if displaysPolicy {
                    if let entry = rule.nativeEntry, entry.syntax != nil {
                        NativeRulePolicyButton(entry: entry).environmentObject(self.appViewModel)
                            .frame(width: self.policyWidth, alignment: .leading)
                    } else {
                        Text(policyText).font(.app(size: T.FontSize.caption, weight: .medium))
                            .foregroundStyle(badge.color).lineLimit(1).frame(width: self.policyWidth, alignment: .leading)
                    }
                }

                VStack(alignment: .trailing, spacing: T.space1) {
                    Text(rule.statistics?.hitCount.map { "\($0)" } ?? "—")
                        .font(.app(size: T.FontSize.body, weight: .regular))
                        .foregroundStyle(rule.statistics != nil ? nativeSecondaryLabel : nativeTertiaryLabel)
                    if let date = rule.statistics?.hitAt {
                        LatencyAgeView(sample: ProxyLatencySample(delay: 1, time: date), language: self.language, showsStaleness: false)
                    } else if stats.hasProvider {
                        Text(self.tr("ui.diagnostics.provider_entries", stats.count)).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .help(self.ruleStatisticsHelp(rule, providerCount: stats.hasProvider ? stats.count : nil))
                if let entry = rule.nativeEntry {
                    self.compactIconButton(
                        symbol: "pencil",
                        label: self.tr("ui.native_rule.edit"),
                        tint: self.nativeInfo.opacity(T.Opacity.solid),
                        size: T.compactRowHeight,
                        fontSize: T.FontSize.callout)
                    {
                        self.appViewModel.openNativeRuleEditor(entry, revision: revision)
                    }
                    .padding(.leading, T.space2)
                    .disabled(!self.appViewModel.canEditQuickRules)
                    if self.showsDeleteColumn {
                        self.compactIconButton(
                            symbol: "trash", label: self.tr("ui.native_rule.delete"),
                            tint: self.nativeCritical, role: .destructive,
                            size: T.compactRowHeight, fontSize: T.FontSize.callout)
                        {
                            self.appViewModel.requestNativeRuleDeletion(entry, revision: revision)
                        }
                        .accessibilityLabel(self.tr("ui.native_rule.delete_row", entry.index + 1))
                        .disabled(!self.appViewModel.canEditQuickRules)
                    }
                }
            }
            .padding(.horizontal, T.space4)
            .frame(height: T.rowHeight)
            .background(nativeHoverRowBackground(hovered))
            .help(rule.nativeEntry?.raw ?? "\(typeText),\(targetText),\(policyText)")
            .nativeContextMenu { self.ruleRowMenuItems(rule, revision: revision) }
        }
    }

    private func ruleRowMenuItems(_ rule: RuleItem, revision: UInt64) -> [CompactMenuItem] {
        let model = self.appViewModel
        var items: [CompactMenuItem] = []
        if let statistics = rule.statistics {
            items.append(.info(model.tr("ui.diagnostics.hit_count", statistics.hitCount.map { "\($0)" } ?? "—")))
            let lastHit = statistics.hitAt.map(ValueFormatter.dateTime) ?? "—"
            items.append(.info(model.tr("ui.diagnostics.last_hit", lastHit)))
        }
        let text = rule.nativeEntry?.raw ?? [rule.type, rule.payload, rule.proxy].compactMap { $0?.trimmedNonEmpty }.joined(separator: ",")
        if !text.isEmpty {
            items.append(.action(model.tr(rule.nativeEntry == nil ? "ui.rule_list.copy_visible" : "ui.rule_list.copy"),
                                 symbol: "doc.on.doc") { model.copyTextToPasteboard(text) })
        }
        let type = NativeRuleSyntax.normalizedType(rule.type ?? "")
        var source: RuleListSource?
        if type == NativeRuleSyntax.normalizedType("RULE-SET"), let name = rule.payload?.trimmedNonEmpty {
            source = model.isRemoteTarget ? .remote(name) : .provider(name)
        } else if rule.nativeEntry?.syntax?.targetsSubRule == true, let name = rule.proxy?.trimmedNonEmpty {
            source = .subrule(name)
        }
        if let source, model.ruleListSources.contains(source), !self.runtimeNavigation {
            items.append(.action(model.tr("ui.rule_list.title"), symbol: "list.bullet.rectangle") {
                model.openRuleLibrary(source)
            })
        }
        if let entry = rule.nativeEntry, !model.isRemoteTarget, !self.runtimeNavigation {
            items.append(.action(model.tr("ui.native_rule.edit"), isDisabled: !model.canEditQuickRules, symbol: "pencil") {
                model.openNativeRuleEditor(entry, revision: revision)
            })
            items.append(.action(model.tr("ui.native_rule.insert_before"), isDisabled: !model.canEditQuickRules, symbol: "plus") {
                model.openNativeRuleInsertion(before: entry, revision: revision)
            })
            items.append(.action(model.tr("ui.native_rule.duplicate"), isDisabled: !model.canEditQuickRules, symbol: "plus.square.on.square") {
                model.openNativeRuleInsertion(before: entry, copy: true, revision: revision)
            })
            items.append(.action(model.tr("ui.native_rule.delete"), role: .destructive,
                                 isDisabled: !model.canEditQuickRules, symbol: "trash") {
                model.requestNativeRuleDeletion(entry, revision: revision)
            })
        }
        items.append(.separator)
        let targets = QuickRuleTarget.from(rule: rule).map { [$0] } ?? []
        return items + QuickRuleContextMenu.menuItems(targets: targets, appViewModel: model)
    }

    private func ruleStatisticsHelp(_ rule: RuleItem, providerCount: Int?) -> String {
        var lines: [String] = []
        if let statistics = rule.statistics {
            lines.append(self.tr("ui.diagnostics.hit_count", statistics.hitCount.map { "\($0)" } ?? "—"))
            lines.append(self.tr("ui.diagnostics.last_hit", statistics.hitAt.map(ValueFormatter.dateTime) ?? "—"))
            lines.append(self.tr("ui.diagnostics.miss_count", statistics.missCount.map { "\($0)" } ?? "—"))
            lines.append(self.tr("ui.diagnostics.last_miss", statistics.missAt.map(ValueFormatter.dateTime) ?? "—"))
            if statistics.disabled == true { lines.append(self.tr("ui.diagnostics.rule_disabled")) }
        } else { lines.append(self.tr("ui.diagnostics.stats_unavailable")) }
        if let providerCount { lines.append(self.tr("ui.diagnostics.provider_entries", providerCount)) }
        lines.append(self.tr("ui.diagnostics.stats_note"))
        return lines.joined(separator: "\n")
    }

    func ruleTypeIcon(for type: String) -> (symbol: String, color: Color) {
        let lower = type.lowercased().replacingOccurrences(of: "-", with: "")
        if lower.contains("ipcidr") {
            return ("globe.americas.fill", nativeInfo.opacity(T.Opacity.solid))
        }
        if lower.contains("domain") || lower.contains("suffix") || lower.contains("keyword") {
            return ("network", nativeTeal.opacity(T.Opacity.solid))
        }
        if lower.contains("ruleset") {
            return ("list.bullet.rectangle.fill", nativeWarning.opacity(T.Opacity.solid))
        }
        return ("circle.grid.2x2.fill", nativeIndigo.opacity(T.Opacity.solid))
    }

    func rulePolicyBadge(for policy: String) -> (symbol: String?, color: Color) {
        let lower = policy.lowercased()
        if lower.contains("fishy") {
            return (
                symbol: "exclamationmark.triangle.fill",
                color: nativeAccent.opacity(T.Opacity.solid))
        }
        return (
            symbol: nil,
            color: nativeSecondaryLabel)
    }

    func ruleStats(
        payload: String,
        providerLookup: [String: ProviderDetail]) -> (count: Int, updatedText: String?, hasProvider: Bool)
    {
        let payloadTrimmed = payload.trimmed
        guard !payloadTrimmed.isEmpty, payloadTrimmed != self.tr("ui.common.na") else {
            return (count: 0, updatedText: nil, hasProvider: false)
        }

        if let provider = providerLookup[payloadTrimmed.lowercased()] {
            let count = max(0, provider.ruleCount ?? 0)
            return (
                count: count,
                updatedText: ValueFormatter.relativeTime(from: provider.updatedAt, language: self.language),
                hasProvider: true)
        }
        return (count: 0, updatedText: nil, hasProvider: false)
    }
}

private struct RuleHoverRow<Content: View>: View {
    @State private var isHovered = false
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        self.content(self.isHovered)
            .onHover { self.isHovered = $0 }
    }
}
