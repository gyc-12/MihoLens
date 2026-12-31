import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

private enum BatchIPQualityProbeMode {
    case full
    case retryFailed
}

struct BatchProbeRunID {
    private var current = UUID()

    @discardableResult
    mutating func renew() -> UUID {
        self.current = UUID()
        return self.current
    }

    func isCurrent(_ runID: UUID) -> Bool {
        runID == self.current
    }

    func ifCurrent(_ runID: UUID, perform update: () -> Void) {
        guard runID == self.current else { return }
        update()
    }
}

private enum BatchIPQualityStepState {
    case pending
    case active
    case done
    case skipped
}

/// Test-only preview seed used to render deterministic visual review states without running a core.
struct BatchIPQualityPreviewState {
    var source: BatchUnlockSource?
    var items: [BatchIPQualityNodeItem]
    var isMainProbeRunning = false
    var isStartingCore = false
    var hasRunOnce = true
    var batch: BatchIPQualityRun?
    var targetChecksByNode: [String: [BatchAIUnlockTarget: NodeTargetCheckRecord]] = [:]
    var deepInspectionsByNode: [String: NodeDeepInspectionReport] = [:]
    var aiReport: AIAdvisorReport?
    var aiConfigured = true
    var aiSettings: AIAdvisorSettings?
    var expandedNodeName: String?
    var selectedDestination: String?
    var sortOption: BatchIPQualitySortOption = .aiRecommended
    var aiPhase: AIAdvisorPhase = .idle
}

struct BatchIPQualityView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @EnvironmentObject var proxyStore: ProxyStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isEnabled) private var isEnabled

    @State private var selectedSource: BatchUnlockSource?
    @Binding var isRunning: Bool
    @State private var isMainProbeRunning = false
    @State private var skipTimedOut = true
    @State private var includeIPv6 = true
    @State private var filter: BatchIPQualityFilter = .all
    @State private var sortOption: BatchIPQualitySortOption = .aiRecommended
    @State private var searchQuery = ""
    @State private var expandedNodeName: String?

    @State private var progress = BatchIPQualityProgress()
    @State private var verificationFailed = false
    @State private var targetChecksByNode: [String: [BatchAIUnlockTarget: NodeTargetCheckRecord]] = [:]
    @State private var deepInspectionsByNode: [String: NodeDeepInspectionReport] = [:]
    @State private var routeVerificationsByNode: [PostSwitchRouteVerificationKey: PostSwitchRouteVerification] = [:]

    @State private var skippedTimedOutCount = 0
    @State private var isStartingCore = false
    @State private var activeWorkerCount = 0
    @State private var hasRunOnce = false
    @State private var errorMessage: String?
    @State private var switchingNode: String?
    @State private var selectedDestination: String?
    @State private var batch: BatchIPQualityRun?
    @AppStorage("miholens.ip_quality.concurrency") private var storedConcurrency = BatchIPQualityProbe.defaultConcurrency
    @AppStorage("miholens.ip_quality.scenario") private var aiScenarioRaw = AIAdvisorScenario.aiPrimary.rawValue
    @AppStorage("miholens.ip_quality.user_hint") private var aiUserHint = ""

    @State private var probeTask: Task<Void, Never>?
    @State private var probeRunID = BatchProbeRunID()

    @State private var nodeDetailTask: Task<Void, Never>?
    @State private var nodeDetailRunID = BatchProbeRunID()
    @State private var samplingStabilityNode: String?

    @State private var routeVerificationTask: Task<Void, Never>?
    @State private var routeVerificationRunID = BatchProbeRunID()
    @State private var verifyingRouteNode: String?

    @State private var aiSettings = AIAdvisorSettings()
    @State private var aiConfigured = false
    @State private var aiShowsSettingsSheet = false
    @State private var showsSettingsPopover = false
    @State private var showsScenarioHintPopover = false
    @State private var showsPayloadPreview = false
    @State private var aiReport: AIAdvisorReport?
    @State private var aiPhase: AIAdvisorPhase = .idle
    @State private var aiError: AIAdvisorError?
    @State private var aiAdvisorTask: Task<Void, Never>?
    @State private var aiAdvisorRunID = BatchProbeRunID()
    @State private var isPreview = false

    private var items: [BatchIPQualityNodeItem] {
        self.progress.items
    }

    private var concurrency: Int {
        min(BatchIPQualityProbe.maxConcurrency, max(1, self.storedConcurrency))
    }

    private var aiScenario: AIAdvisorScenario {
        AIAdvisorScenario(rawValue: self.aiScenarioRaw) ?? .aiPrimary
    }

    private var isRunningAIAdvisor: Bool {
        self.aiPhase != .idle
    }

    private var isAnyProbeBusy: Bool {
        self.isMainProbeRunning
            || self.isRunningAIAdvisor
            || self.samplingStabilityNode != nil
            || self.verifyingRouteNode != nil
    }

    private var groups: [ProxyGroup] {
        self.proxyStore.proxyGroups
    }

    private var availableProviders: [String] {
        var names = self.proxyStore.sortedProxyProviderNames.filter { name in
            !(self.proxyStore.proxyProvidersDetail[name]?.proxies ?? []).isEmpty
        }
        if let selectedProvider = self.selectedSource?.providerName, !names.contains(selectedProvider) {
            names.insert(selectedProvider, at: 0)
        }
        return names
    }

    private var resolvedSource: BatchUnlockSource? {
        switch self.selectedSource {
        case let .group(name):
            if self.groups.contains(where: { $0.name == name }) {
                return .group(name)
            }
        case let .provider(name):
            if self.proxyStore.proxyProvidersDetail[name] != nil || self.availableProviders.contains(name) {
                return .provider(name)
            }
        case nil:
            break
        }
        if let firstGroup = self.groups.first {
            return .group(firstGroup.name)
        }
        if let firstProvider = self.availableProviders.first {
            return .provider(firstProvider)
        }
        return nil
    }

    private var currentGroup: ProxyGroup? {
        guard let name = self.resolvedSource?.groupName else { return nil }
        return self.groups.first { $0.name == name }
    }

    private var currentProviderDetail: ProviderDetail? {
        guard let name = self.resolvedSource?.providerName else { return nil }
        return self.proxyStore.proxyProvidersDetail[name]
    }

    private var optionsChanged: Bool {
        guard let batch else { return false }
        return batch.skipTimedOut != self.skipTimedOut || batch.scope.includeIPv6 != self.includeIPv6
    }

    private var hasCompleteBatch: Bool {
        guard let batch else { return false }
        return self.progress.isAllCompleted && batch.isComplete(self.items)
    }

    private var hasCurrentResults: Bool {
        guard let batch, !self.verificationFailed, !self.optionsChanged else { return false }
        return batch.source == self.resolvedSource && batch.isCurrent(in: self.appViewModel)
    }

    private var succeededNodeNames: Set<String> {
        Set(self.items.filter { $0.status.isSucceeded }.map(\.nodeName))
    }

    private var completedCount: Int {
        self.progress.completedCount
    }

    private var succeededCount: Int {
        self.items.filter { $0.status.isSucceeded }.count
    }

    private var failedCount: Int {
        self.items.filter { $0.status.isFailure }.count
    }

    private var lowRiskCount: Int {
        self.items.filter { BatchIPQualityFilter.lowRisk.matches($0.status) }.count
    }

    private var residentialCount: Int {
        self.items.filter { BatchIPQualityFilter.residential.matches($0.status) }.count
    }

    private var allUnlockedCount: Int {
        self.items.filter { item in
            BatchIPQualityFilter.allUnlocked.matches(
                item.status,
                targetChecks: self.targetChecksByNode[item.nodeName] ?? [:])
        }.count
    }

    private var retryFailedNodes: [String] {
        BatchIPQualityCandidateBuilder.retryNodes(
            from: self.items,
            candidates: self.currentSelection.nodes)
    }

    private var nodeLatencies: [String: Int] {
        self.appViewModel.latestNodeLatencyMap(for: self.items.map(\.nodeName))
    }

    private var distribution: BatchIPQualityExitDistribution {
        BatchIPQualityExitDistribution.summarize(from: self.items)
    }

    private var sharedIPCounts: [String: Int] {
        BatchIPQualityCandidateBuilder.sharedIPCounts(from: self.items)
    }

    private var sharedIPCountsByNode: [String: Int] {
        let counts = self.sharedIPCounts
        var result: [String: Int] = [:]
        result.reserveCapacity(self.items.count)
        for item in self.items {
            guard let canonical = item.status.report.flatMap({ BatchIPQualityProbe.canonicalIP($0.primaryIP) }) else {
                continue
            }
            result[item.nodeName] = counts[canonical] ?? 1
        }
        return result
    }

    private var nodeReportsByName: [String: NodeIPQualityReport] {
        Dictionary(uniqueKeysWithValues: self.items.compactMap { item in
            item.status.report.map { (item.nodeName, $0) }
        })
    }

    private var destinations: [BatchUnlockDestination] {
        guard self.hasCurrentResults, self.appViewModel.processManager.isRunning else { return [] }
        return BatchUnlockDestination.choices(
            groups: self.groups,
            source: self.resolvedSource,
            providers: self.proxyStore.proxyProvidersDetail,
            eligibleNodeNames: self.succeededNodeNames)
    }

    private var selectedDestinationChoice: BatchUnlockDestination? {
        self.destinations.first { $0.id == self.selectedDestination }
    }

    private var currentSelection: BatchUnlockCandidateSelection {
        guard let source = self.resolvedSource else {
            return BatchUnlockCandidateSelection(nodes: [], skippedTimedOutCount: 0, skippedBuiltInCount: 0)
        }
        switch source {
        case .group:
            guard let group = self.currentGroup else {
                return BatchUnlockCandidateSelection(nodes: [], skippedTimedOutCount: 0, skippedBuiltInCount: 0)
            }
            return BatchUnlockCandidateBuilder.candidates(
                from: group.all,
                timedOutNodes: self.proxyStore.timedOutNodes,
                skipTimedOut: self.skipTimedOut)
        case .provider:
            let proxies = self.currentProviderDetail?.proxies ?? []
            let providerTimedOut = Set(proxies.compactMap { node in
                ProxyLatencySample.hasConsecutiveTimeouts(node.latencyHistory) && node.delayHistory.last == 0
                    ? node.name
                    : nil
            })
            return BatchUnlockCandidateBuilder.candidates(
                from: proxies.map(\.name),
                timedOutNodes: self.proxyStore.timedOutNodes.union(providerTimedOut),
                skipTimedOut: self.skipTimedOut)
        }
    }

    private var emptyNodesMessage: String {
        self.resolvedSource?.providerName != nil
            ? self.tr("ui.batch_unlock.empty_provider_nodes")
            : self.tr("ui.batch_unlock.empty_nodes")
    }

    private var currentAIReport: AIAdvisorReport? {
        self.aiReport
    }

    private var aiContextFingerprint: String {
        AIAdvisorDataFingerprint.contextFingerprint(
            scenario: self.aiScenario,
            userHint: self.aiUserHint,
            redacted: self.aiSettings.redactSensitiveData)
    }

    private var isAIReportContextStale: Bool {
        guard let report = self.currentAIReport else { return false }
        return report.analysisContextFingerprint != self.aiContextFingerprint
    }

    private var isAIReportStale: Bool {
        guard let report = self.currentAIReport else { return false }
        if self.lastCompleted?.aiReportIsStale == true, self.lastCompleted?.aiReport == report {
            return true
        }
        return report.analysisContextFingerprint != self.aiContextFingerprint
    }

    private var aiValidNodeCount: Int {
        self.succeededCount
    }

    private var effectiveSortOption: BatchIPQualitySortOption {
        if self.sortOption == .aiRecommended {
            guard let report = self.currentAIReport, !report.rankings.isEmpty else {
                return .riskScore
            }
        }
        return self.sortOption
    }

    private var filteredItems: [BatchIPQualityNodeItem] {
        let latencies = self.nodeLatencies
        let matches = self.items.filter { item in
            let checks = self.targetChecksByNode[item.nodeName] ?? [:]
            guard self.filter.matches(item.status, targetChecks: checks) else { return false }
            return BatchIPQualityCandidateBuilder.matchesSearch(item, query: self.searchQuery, targetChecks: checks)
        }
        return BatchIPQualityCandidateBuilder.sortedItems(
            matches,
            sortBy: self.effectiveSortOption,
            latencies: latencies,
            targetChecks: self.targetChecksByNode,
            preferredTarget: nil,
            aiRanking: self.currentAIReport?.rankingOrderMap ?? [:])
    }

    private var showChecking: Bool {
        self.isMainProbeRunning || self.isRunningAIAdvisor
    }

    private var showPrecheck: Bool {
        !self.showChecking && !self.hasRunOnce
    }

    private var showsReportCard: Bool {
        self.hasCompleteBatch && self.succeededCount > 0
    }

    private var canStartProbe: Bool {
        self.appViewModel.canRunBatchAIUnlock
            && !self.isAnyProbeBusy
            && self.switchingNode == nil
            && self.resolvedSource != nil
            && !self.currentSelection.nodes.isEmpty
    }

    private var canRetryFailed: Bool {
        self.hasCurrentResults
            && self.hasCompleteBatch
            && !self.isAnyProbeBusy
            && self.switchingNode == nil
            && !self.retryFailedNodes.isEmpty
    }

    private var canRunNodeTools: Bool {
        self.canStartProbe && self.hasCurrentResults && self.hasCompleteBatch
    }

    private var showsScenarioRegenerateLink: Bool {
        self.currentAIReport != nil
            && self.isAIReportContextStale
            && self.aiConfigured
            && !self.isAnyProbeBusy
            && self.switchingNode == nil
    }

    private var hintInfo: (text: String, tint: Color, symbol: String)? {
        if let key = self.appViewModel.batchAIUnlockUnavailableReasonKey {
            let text: String = if key == "ui.batch_unlock.error.remote_unsupported" {
                self.tr("ui.batch_ip_quality.error.remote_unsupported")
            } else {
                self.tr(key)
            }
            return (text, self.nativeWarning, "exclamationmark.triangle")
        }
        let batchIsStale = self.hasRunOnce && self.batch != nil && !self.showChecking
            && (self.verificationFailed || self.resolvedSource != self.batch?.source || self.batch?.isCurrent(in: self.appViewModel) == false)
        if batchIsStale {
            return (self.tr("ui.batch_unlock.stale"), self.nativeWarning, "clock.arrow.circlepath")
        }
        if self.optionsChanged {
            return (self.tr("ui.batch_ip_quality.options_changed"), self.nativeWarning, "slider.horizontal.3")
        }
        if self.currentAIReport != nil, self.isAIReportStale, !self.isRunningAIAdvisor {
            return (self.tr("ui.ip_quality.ai_stale_hint"), self.nativeWarning, "sparkles")
        }
        return nil
    }

    private var startCoreStepState: BatchIPQualityStepState {
        if self.isStartingCore { return .active }
        if self.isMainProbeRunning || self.isRunningAIAdvisor || self.hasCompleteBatch || self.progress.completedCount > 0 {
            return .done
        }
        return .pending
    }

    private var nodesStepState: BatchIPQualityStepState {
        if self.hasCompleteBatch { return .done }
        if self.isMainProbeRunning, !self.isStartingCore { return .active }
        return .pending
    }

    private var aiStepState: BatchIPQualityStepState {
        if !self.aiConfigured { return .skipped }
        if self.isRunningAIAdvisor { return .active }
        if self.currentAIReport != nil { return .done }
        return .pending
    }

    init(initialSource: BatchUnlockSource?, isRunning: Binding<Bool>, preview: BatchIPQualityPreviewState? = nil) {
        self._isRunning = isRunning
        if let preview {
            self._selectedSource = State(initialValue: preview.source ?? initialSource)
            self._progress = State(initialValue: BatchIPQualityProgress(preview.items))
            self._targetChecksByNode = State(initialValue: preview.targetChecksByNode)
            self._deepInspectionsByNode = State(initialValue: preview.deepInspectionsByNode)
            self._aiReport = State(initialValue: preview.aiReport)
            self._aiConfigured = State(initialValue: preview.aiConfigured)
            self._aiSettings = State(initialValue: preview.aiSettings ?? AIAdvisorSettings())
            self._isMainProbeRunning = State(initialValue: preview.isMainProbeRunning)
            self._isStartingCore = State(initialValue: preview.isStartingCore)
            self._hasRunOnce = State(initialValue: preview.hasRunOnce)
            self._batch = State(initialValue: preview.batch)
            self._expandedNodeName = State(initialValue: preview.expandedNodeName)
            self._selectedDestination = State(initialValue: preview.selectedDestination)
            self._sortOption = State(initialValue: preview.sortOption)
            self._aiPhase = State(initialValue: preview.aiPhase)
            self._isPreview = State(initialValue: true)
        } else {
            self._selectedSource = State(initialValue: initialSource)
        }
    }

    private func syncExternalRunningState() {
        let busy = self.isAnyProbeBusy
        if self.isRunning != busy {
            self.isRunning = busy
        }
    }

    private func verifyProviderVersions() async -> Bool {
        guard self.hasCurrentResults, let batch else { return false }
        let scope = batch.scope
        guard let client = try? self.appViewModel.clientOrThrow(),
              let summary: ProviderSummary = try? await client.request(.proxyProviders),
              !Task.isCancelled, self.appViewModel.apiClient === client, self.hasCurrentResults,
              self.batch == batch else { return false }
        let current = self.appViewModel.visibleRuntimeProviders(summary.providers)
        guard batch.matchesProviders(current) else {
            self.appViewModel.publishRuntimeProxyProviders(summary.providers)
            return false
        }
        if !scope.selectedRoutes.isEmpty || !scope.dialerRoutes.isEmpty {
            guard let groups: ProxyGroupsResponse = try? await client.request(.proxies),
                  !Task.isCancelled, self.appViewModel.apiClient === client, self.hasCurrentResults,
                  self.batch == batch
            else { return false }
            var runtimeDialers: [String: String] = [:]
            for detail in current.values {
                for node in detail.proxies ?? [] {
                    if let dialer = node.dialerProxy { runtimeDialers[node.name] = dialer }
                }
            }
            guard scope.matchesRuntimeSelections(groups.proxies, runtimeDialers: runtimeDialers) else {
                return false
            }
        }
        return true
    }

    private func defaultDestination(for source: BatchUnlockSource?) -> String? {
        guard let groupName = source?.groupName,
              let group = self.groups.first(where: { $0.name == groupName }),
              ["selector", "select"].contains(group.type?.lowercased() ?? "")
        else { return nil }
        return groupName
    }

    private var lastCompleted: BatchIPQualityHistory.Result? {
        guard let source = self.resolvedSource else { return nil }
        return self.appViewModel.ipQualityHistory.lastCompleted(for: source, in: self.appViewModel)
    }

    var body: some View {
        ModalSheetPage {
            VStack(alignment: .leading, spacing: T.space12) {
                self.toolbar
                if let hint = self.hintInfo {
                    SheetNote(text: hint.text, tint: hint.tint, symbol: hint.symbol)
                }
                if let errorMessage {
                    SheetNote(
                        text: errorMessage,
                        tint: self.nativeCritical.opacity(T.Opacity.solid),
                        symbol: "exclamationmark.triangle")
                        .appSectionCard(padding: T.space10)
                }
                if self.showPrecheck {
                    self.precheckCard
                } else if self.showChecking {
                    self.progressCard
                    if self.showsReportCard {
                        self.reportCard
                    }
                    self.matrixCard(rows: self.progress.items, isChecking: true)
                } else if self.hasRunOnce {
                    if self.showsReportCard {
                        self.reportCard
                    }
                    self.matrixCard(rows: self.filteredItems, isChecking: false)
                }
            }
        } footer: {
            self.footerBar
        }
        .sheet(isPresented: self.$aiShowsSettingsSheet) {
            AIAdvisorSettingsSheetView(
                defaults: self.appViewModel.defaults,
                previewProvider: { redacted in
                    try self.aiPreviewJSON(redacted: redacted)
                },
                resolveProxyEndpoint: { await self.appViewModel.resolveAIAdvisorProxyEndpoint() },
                onSaved: {
                    self.refreshAIConfiguration()
                    self.autoStartAIAnalysisIfNeeded()
                })
                .environmentObject(self.appViewModel)
        }
        .sheet(isPresented: self.$showsPayloadPreview) {
            self.payloadPreviewSheet
        }
        .onAppear {
            guard !self.isPreview else { return }
            self.selectedSource = self.resolvedSource
            self.refreshAIConfiguration()
            self.reloadResults()
        }
        .onChange(of: self.resolvedSource) { _ in
            guard !self.isPreview else { return }
            self.reloadResults()
        }
        .onChange(of: self.skipTimedOut) { _ in
            guard !self.isPreview else { return }
            if !self.hasRunOnce { self.showPending(self.currentSelection) }
        }
        .onDisappear {
            guard !self.isPreview else { return }
            self.stopAllTasks()
            self.batch = nil
        }
    }

    private var toolbar: some View {
        HStack(spacing: T.space8) {
            if let source = self.resolvedSource {
                Picker("", selection: Binding<BatchUnlockSource>(
                    get: { source },
                    set: { self.selectedSource = $0 }))
                {
                    if !self.availableProviders.isEmpty && !self.groups.isEmpty {
                        Section(self.tr("ui.section.proxy_providers")) {
                            ForEach(self.availableProviders, id: \.self) { providerName in
                                Text(verbatim: self.tr("ui.ip_quality.source_provider", providerName))
                                    .tag(BatchUnlockSource.provider(providerName))
                            }
                        }
                        Section(self.tr("ui.section.proxy_groups")) {
                            ForEach(self.groups, id: \.name) { item in
                                Text(verbatim: self.tr("ui.ip_quality.source_group", item.name))
                                    .tag(BatchUnlockSource.group(item.name))
                            }
                        }
                    } else if !self.availableProviders.isEmpty {
                        ForEach(self.availableProviders, id: \.self) { providerName in
                            Text(verbatim: self.tr("ui.ip_quality.source_provider", providerName))
                                .tag(BatchUnlockSource.provider(providerName))
                        }
                    } else {
                        ForEach(self.groups, id: \.name) { item in
                            Text(verbatim: self.tr("ui.ip_quality.source_group", item.name))
                                .tag(BatchUnlockSource.group(item.name))
                        }
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: 300, alignment: .leading)
                .disabled(self.isAnyProbeBusy || self.switchingNode != nil)
            } else {
                Text(self.tr("ui.empty.proxy_groups"))
                    .font(.app(size: T.FontSize.callout))
                    .foregroundStyle(.secondary)
            }
            Text(verbatim: self.tr(
                "ui.ip_quality.node_count",
                self.hasRunOnce ? self.items.count : self.currentSelection.nodes.count))
                .font(.appMono(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 0)
            self.scenarioMenu
            self.settingsButton
        }
        .frame(minHeight: 28)
    }

    private var scenarioMenu: some View {
        Menu {
            ForEach(AIAdvisorScenario.allCases) { scenario in
                Button {
                    self.aiScenarioRaw = scenario.rawValue
                    if scenario == .custom {
                        self.showsScenarioHintPopover = true
                    }
                } label: {
                    if self.aiScenario == scenario {
                        Label(self.tr(scenario.titleKey), systemImage: "checkmark")
                    } else {
                        Text(self.tr(scenario.titleKey))
                    }
                }
            }
        } label: {
            Text(verbatim: self.tr("ui.ip_quality.scenario", self.tr(self.aiScenario.titleKey)))
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(self.nativePrimaryLabel)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(self.isAnyProbeBusy || self.switchingNode != nil)
        .popover(isPresented: self.$showsScenarioHintPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: T.space8) {
                Text(self.tr("ui.ip_quality.scenario_hint_label"))
                    .font(.app(size: T.FontSize.caption, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField(self.tr("ui.ip_quality.scenario_hint_placeholder"), text: self.$aiUserHint)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(width: 280)
                    .onSubmit { self.showsScenarioHintPopover = false }
            }
            .padding(T.space10)
        }
    }

    private var settingsButton: some View {
        Button {
            self.showsSettingsPopover.toggle()
        } label: {
            Image(systemName: "gearshape")
                .font(.app(size: T.FontSize.callout, weight: .medium))
                .foregroundStyle(self.nativeSecondaryLabel)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(self.isAnyProbeBusy || self.switchingNode != nil)
        .help(self.tr("ui.ip_quality.settings_help"))
        .popover(isPresented: self.$showsSettingsPopover, arrowEdge: .bottom) {
            self.settingsPopover
        }
    }

    private var settingsPopover: some View {
        VStack(alignment: .leading, spacing: T.space10) {
            HStack(spacing: T.space8) {
                Text(self.tr("ui.batch_ip_quality.concurrency"))
                    .font(.app(size: T.FontSize.caption, weight: .medium))
                Spacer(minLength: 0)
                Picker(self.tr("ui.batch_ip_quality.concurrency"), selection: Binding(
                    get: { self.concurrency },
                    set: { self.storedConcurrency = $0 }))
                {
                    ForEach(1...BatchIPQualityProbe.maxConcurrency, id: \.self) { count in
                        Text(verbatim: String(count)).tag(count)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 64)
            }
            if self.concurrency > BatchIPQualityProbe.defaultConcurrency {
                SheetNote(
                    text: self.tr("ui.batch_ip_quality.concurrency_warning"),
                    tint: self.nativeWarning,
                    symbol: "exclamationmark.triangle")
            }
            Toggle(isOn: self.$skipTimedOut) {
                Text(self.tr("ui.batch_unlock.skip_timed_out"))
                    .font(.app(size: T.FontSize.callout))
            }
            .toggleStyle(.checkbox)
            Toggle(isOn: self.$includeIPv6) {
                Text(self.tr("ui.ip_quality.include_ipv6"))
                    .font(.app(size: T.FontSize.callout))
            }
            .toggleStyle(.checkbox)
            Divider()
            Button {
                self.showsSettingsPopover = false
                self.aiShowsSettingsSheet = true
            } label: {
                Label(self.tr("ui.ip_quality.ai_settings"), systemImage: "sparkles")
                    .font(.app(size: T.FontSize.caption, weight: .medium))
            }
            .buttonStyle(.link)
            .controlSize(.small)
        }
        .padding(T.space12)
        .frame(width: 260)
    }

    private var precheckCard: some View {
        VStack(alignment: .leading, spacing: T.space12) {
            if self.currentSelection.nodes.isEmpty {
                Text(self.emptyNodesMessage)
                    .font(.app(size: T.FontSize.callout))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: T.space4) {
                    Text(verbatim: self.tr(
                        "ui.ip_quality.ready_title",
                        self.resolvedSource?.name ?? "—",
                        self.currentSelection.nodes.count))
                        .font(.app(size: T.FontSize.title3, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(self.tr("ui.ip_quality.ready_description"))
                        .font(.app(size: T.FontSize.callout))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(self.tr("ui.ip_quality.check_contents"))
                    .font(.app(size: T.FontSize.caption, weight: .semibold))
                    .foregroundStyle(.secondary)
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(minimum: 0, maximum: .infinity), spacing: T.space10),
                        GridItem(.flexible(minimum: 0, maximum: .infinity), spacing: T.space10),
                    ],
                    spacing: T.space10)
                {
                    self.contentCell(
                        symbol: "shield.lefthalf.filled",
                        tint: self.nativePositive,
                        title: self.tr("ui.ip_quality.content.profile_title"),
                        subtitle: self.tr("ui.ip_quality.content.profile_subtitle"))
                    self.contentCell(
                        symbol: "building.columns",
                        tint: self.nativeInfo,
                        title: self.tr("ui.ip_quality.content.ownership_title"),
                        subtitle: self.tr("ui.ip_quality.content.ownership_subtitle"))
                    self.contentCell(
                        symbol: "lock.open",
                        tint: self.nativeTeal,
                        title: self.tr("ui.ip_quality.content.unlock_title"),
                        subtitle: self.tr("ui.ip_quality.content.unlock_subtitle"))
                    self.contentCell(
                        symbol: "sparkles",
                        tint: self.nativePurple,
                        title: self.tr("ui.ip_quality.content.ai_title"),
                        subtitle: self.tr("ui.ip_quality.content.ai_subtitle"),
                        showsConfigureLink: !self.aiConfigured)
                }
            }
        }
        .appSectionCard(padding: T.space16)
        .padding(.top, T.space8)
    }

    private func contentCell(
        symbol: String,
        tint: Color,
        title: String,
        subtitle: String,
        showsConfigureLink: Bool = false) -> some View
    {
        HStack(alignment: .top, spacing: T.space8) {
            Image(systemName: symbol)
                .font(.app(size: T.FontSize.callout, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 22, height: 22)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            VStack(alignment: .leading, spacing: T.space2) {
                Text(title)
                    .font(.app(size: T.FontSize.callout, weight: .semibold))
                    .foregroundStyle(self.nativePrimaryLabel)
                Text(subtitle)
                    .font(.app(size: T.FontSize.caption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if showsConfigureLink {
                    Button(self.tr("ui.ip_quality.content.ai_unconfigured_link")) {
                        self.aiShowsSettingsSheet = true
                    }
                    .buttonStyle(.link)
                    .controlSize(.small)
                    .font(.app(size: T.FontSize.caption, weight: .medium))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(T.space8)
        .frame(maxWidth: .infinity, minHeight: 62, alignment: .topLeading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous))
    }

    private var progressCard: some View {
        let total = max(1, self.items.count)
        let done = self.completedCount
        let failed = self.failedCount
        return VStack(alignment: .leading, spacing: T.space8) {
            HStack(spacing: T.space6) {
                self.stepView(
                    title: self.tr("ui.ip_quality.step.start_core"),
                    state: self.startCoreStepState)
                self.stepArrow
                self.stepView(
                    title: self.tr("ui.ip_quality.step.nodes", done, total),
                    state: self.nodesStepState)
                self.stepArrow
                self.stepView(
                    title: self.tr("ui.ip_quality.step.ai_report"),
                    state: self.aiStepState,
                    suffix: self.aiConfigured ? nil : self.tr("ui.ip_quality.step.ai_unconfigured"))
                Spacer(minLength: 0)
            }
            if self.isMainProbeRunning {
                ProgressView(value: Double(done), total: Double(total))
                    .progressViewStyle(.linear)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }
            Text(verbatim: self.tr("ui.ip_quality.progress.caption", self.concurrency, done, failed))
                .font(.appMono(size: T.FontSize.caption))
                .foregroundStyle(.secondary)
        }
        .appSectionCard(padding: T.space12)
    }

    private var stepArrow: some View {
        Image(systemName: "chevron.right")
            .font(.app(size: T.FontSize.micro, weight: .semibold))
            .foregroundStyle(self.nativeTertiaryLabel)
    }

    private func stepView(title: String, state: BatchIPQualityStepState, suffix: String? = nil) -> some View {
        HStack(spacing: T.space4) {
            switch state {
            case .done:
                Image(systemName: "checkmark.circle.fill")
                    .font(.app(size: T.FontSize.caption, weight: .semibold))
                    .foregroundStyle(self.nativePositive)
            case .active:
                ProgressView().controlSize(.mini)
            case .pending:
                Image(systemName: "circle")
                    .font(.app(size: T.FontSize.caption))
                    .foregroundStyle(self.nativeTertiaryLabel)
            case .skipped:
                Image(systemName: "minus.circle")
                    .font(.app(size: T.FontSize.caption))
                    .foregroundStyle(self.nativeTertiaryLabel)
            }
            Text(verbatim: title)
                .font(.app(size: T.FontSize.caption, weight: state == .active ? .semibold : .regular))
                .foregroundStyle(state == .active ? self.nativePrimaryLabel : self.nativeSecondaryLabel)
                .lineLimit(1)
                .fixedSize()
            if let suffix {
                Text(verbatim: suffix)
                    .font(.app(size: T.FontSize.caption))
                    .foregroundStyle(self.nativeTertiaryLabel)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }

    private var reportCard: some View {
        BatchIPQualityReportCard(
            report: self.currentAIReport,
            phase: self.aiPhase,
            error: self.aiError,
            aiConfigured: self.aiConfigured,
            settings: self.aiSettings,
            isStale: self.isAIReportStale,
            detectedAt: self.batch?.startedAt,
            validNodeCount: self.aiValidNodeCount,
            destinations: self.destinations,
            destinationID: Binding(
                get: { self.selectedDestination },
                set: { self.selectedDestination = $0 }),
            destinationCurrent: self.selectedDestinationChoice?.current,
            eligibleNodes: self.selectedDestinationChoice?.eligible ?? [],
            switchingNode: self.switchingNode,
            isBusy: self.isAnyProbeBusy,
            nodeReports: self.nodeReportsByName,
            sharedIPCounts: self.sharedIPCountsByNode,
            targetChecksByNode: self.targetChecksByNode,
            onRegenerate: { self.startAIAnalysis() },
            onCopyReport: { if let report = self.currentAIReport { self.copyAIReport(report) } },
            onViewPayload: { self.showsPayloadPreview = true },
            onConfigureAI: { self.aiShowsSettingsSheet = true },
            onStop: { self.stopAIAdvisor() },
            onRetry: { self.startAIAnalysis() },
            onSwitchNode: { nodeName in
                if let destination = self.selectedDestination {
                    self.switchToNode(nodeName, group: destination)
                }
            },
            onSwitchProxyAndRetry: { self.switchAIProxyRouteAndRetry() })
    }

    private func matrixCard(rows: [BatchIPQualityNodeItem], isChecking: Bool) -> some View {
        // Compute per-render lookups once, not per row, so large batches stay responsive.
        let latencies = self.nodeLatencies
        let sharedCountsByNode = self.sharedIPCountsByNode
        let destinationChoices = self.destinations
        let selectedChoice = destinationChoices.first { $0.id == self.selectedDestination }
        let aiReport = self.currentAIReport
        // Only recommended/candidate entries carry a positive rank; avoid/unranked/failed rows stay blank.
        let aiPositiveRanks = aiReport?.positiveRankMap ?? [:]
        var rankingByNode: [String: AIAdvisorRankingItem] = [:]
        if let aiReport {
            for ranking in aiReport.rankings where rankingByNode[ranking.nodeName] == nil {
                rankingByNode[ranking.nodeName] = ranking
            }
        }
        let expandedNodeName = self.expandedNodeName
        let targetChecksByNode = self.targetChecksByNode
        let deepInspectionsByNode = self.deepInspectionsByNode
        let selectedDestination = self.selectedDestination
        let switchingNode = self.switchingNode
        let samplingStabilityNode = self.samplingStabilityNode
        let verifyingRouteNode = self.verifyingRouteNode
        let canRunNodeTools = self.canRunNodeTools
        let canCopySummary = self.hasCurrentResults && self.hasCompleteBatch
        let batchStartedAt = self.batch?.startedAt
        let showsReportCard = self.showsReportCard

        return VStack(alignment: .leading, spacing: T.space8) {
            AppSectionHeader(
                self.tr("ui.ip_quality.matrix.title"),
                count: "\(self.items.count)")
            {
                HStack(spacing: T.space8) {
                    if !isChecking, !showsReportCard, self.succeededCount > 0, !destinationChoices.isEmpty {
                        self.destinationPicker
                    }
                    if !isChecking {
                        self.sortMenu
                    }
                    if !isChecking, self.failedCount > 0 {
                        Button(self.tr("ui.ip_quality.retry_failed", self.failedCount)) {
                            self.startProbe(mode: .retryFailed)
                        }
                        .buttonStyle(.link)
                        .controlSize(.small)
                        .disabled(!self.canRetryFailed)
                    }
                }
            }
            if !isChecking, !showsReportCard, let batchStartedAt {
                self.detectionTimeCaption(batchStartedAt)
            }
            if !isChecking {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: T.space4) {
                        self.filterChip(
                            title: self.tr("ui.batch_unlock.filter.all"),
                            count: self.items.count,
                            selected: self.filter == .all) { self.filter = .all }
                        self.filterChip(
                            title: self.tr("ui.batch_ip_quality.filter.low_risk"),
                            count: self.lowRiskCount,
                            selected: self.filter == .lowRisk) { self.filter = .lowRisk }
                        self.filterChip(
                            title: self.tr("ui.ip_quality.filter.all_unlocked"),
                            count: self.allUnlockedCount,
                            selected: self.filter == .allUnlocked) { self.filter = .allUnlocked }
                        self.filterChip(
                            title: self.tr("ui.batch_ip_quality.filter.residential"),
                            count: self.residentialCount,
                            selected: self.filter == .residential) { self.filter = .residential }
                        self.filterChip(
                            title: self.tr("ui.batch_ip_quality.filter.failed"),
                            count: self.failedCount,
                            selected: self.filter == .failed) { self.filter = .failed }
                    }
                }
                if self.items.count > 12 {
                    self.filterTextField(self.tr("ui.batch_ip_quality.search_placeholder"), text: self.$searchQuery)
                }
            }
            if rows.isEmpty {
                HStack(spacing: T.space8) {
                    Text(self.tr("ui.batch_unlock.empty_filtered"))
                        .font(.app(size: T.FontSize.callout))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if !isChecking {
                        Button(self.tr("ui.action.reset_filters")) {
                            self.filter = .all
                            self.searchQuery = ""
                        }
                        .appBorderedButtonStyle()
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, T.space8)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    BatchIPQualityMatrixHeaderRow()
                    Divider().opacity(0.4)
                    LazyVStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                            let isExpanded = expandedNodeName == item.nodeName
                            let checks = targetChecksByNode[item.nodeName] ?? [:]
                            let sharedCount = sharedCountsByNode[item.nodeName] ?? 1
                            let rank = aiPositiveRanks[item.nodeName]
                            let isCurrent = selectedChoice?.current == item.nodeName
                            VStack(spacing: 0) {
                                BatchIPQualityMatrixRow(
                                    item: item,
                                    rank: rank,
                                    realLatencyMs: latencies[item.nodeName],
                                    targetChecks: checks,
                                    isCurrent: isCurrent,
                                    isExpanded: isExpanded,
                                    showsDivider: !isExpanded && index < rows.count - 1,
                                    onToggleExpand: {
                                        guard item.status.isFinished else { return }
                                        self.expandedNodeName = isExpanded ? nil : item.nodeName
                                    })
                                if isExpanded {
                                    BatchIPQualityDetailView(
                                        item: item,
                                        sharedIPCount: sharedCount,
                                        targetChecks: checks,
                                        inspection: deepInspectionsByNode[item.nodeName],
                                        routeVerification: self.routeVerification(for: item.nodeName),
                                        aiRankingItem: rankingByNode[item.nodeName],
                                        isCurrentSelection: isCurrent,
                                        canSwitch: selectedChoice?.eligible.contains(item.nodeName) == true,
                                        switchBusy: switchingNode != nil,
                                        isSwitching: switchingNode == item.nodeName,
                                        canRunProbes: canRunNodeTools,
                                        canVerifyRoute: isCurrent && selectedDestination != nil && canRunNodeTools,
                                        canCopySummary: canCopySummary,
                                        isSamplingStability: samplingStabilityNode == item.nodeName,
                                        isVerifyingRoute: verifyingRouteNode == item.nodeName,
                                        onSwitch: {
                                            if let destination = selectedDestination {
                                                self.switchToNode(item.nodeName, group: destination)
                                            }
                                        },
                                        onRunStability: { self.runStabilityCheck(for: item.nodeName) },
                                        onVerifyRoute: { target in
                                            if let destination = selectedDestination {
                                                self.verifyPostSwitchRoute(
                                                    for: item.nodeName,
                                                    group: destination,
                                                    domain: target.verificationDomain)
                                            }
                                        },
                                        onCopySummary: { summary in
                                            self.copyVerified {
                                                self.appViewModel.copyDiagnosticSummary(summary)
                                            }
                                        })
                                        .padding(.horizontal, T.space6)
                                        .padding(.bottom, T.space8)
                                    if index < rows.count - 1 {
                                        Divider().opacity(0.4).padding(.leading, 26)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .appSectionCard(padding: T.space12)
    }

    private func detectionTimeCaption(_ date: Date) -> some View {
        HStack(spacing: T.space4) {
            Image(systemName: "clock")
                .font(.app(size: T.FontSize.micro, weight: .medium))
            Text(verbatim: self.tr(
                "ui.batch_ip_quality.batch_time",
                date.formatted(date: .numeric, time: .shortened)))
                .font(.app(size: T.FontSize.caption))
        }
        .foregroundStyle(.secondary)
    }

    private var destinationPicker: some View {
        HStack(spacing: T.space4) {
            Text(self.tr("ui.batch_unlock.destination"))
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Picker("", selection: Binding(
                get: { self.selectedDestination },
                set: { self.selectedDestination = $0 }))
            {
                Text(self.tr("ui.batch_unlock.choose_destination")).tag(nil as String?)
                ForEach(self.destinations) { choice in
                    Text(verbatim: choice.id).tag(Optional(choice.id))
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 120)
            .disabled(self.switchingNode != nil || self.isAnyProbeBusy)
        }
    }

    private var sortMenu: some View {
        let options: [BatchIPQualitySortOption] = self.currentAIReport != nil
            ? [.aiRecommended, .riskScore, .latency, .unlockedCount]
            : [.riskScore, .latency, .unlockedCount]
        return Menu {
            ForEach(options, id: \.self) { option in
                Button {
                    self.sortOption = option
                } label: {
                    if self.effectiveSortOption == option {
                        Label(self.sortTitle(option), systemImage: "checkmark")
                    } else {
                        Text(self.sortTitle(option))
                    }
                }
            }
        } label: {
            HStack(spacing: T.space4) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.app(size: T.FontSize.micro, weight: .semibold))
                Text(verbatim: self.sortTitle(self.effectiveSortOption))
                    .font(.app(size: T.FontSize.caption, weight: .medium))
            }
            .foregroundStyle(self.nativePrimaryLabel)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(self.isAnyProbeBusy || self.switchingNode != nil)
    }

    private func sortTitle(_ option: BatchIPQualitySortOption) -> String {
        switch option {
        case .aiRecommended: self.tr("ui.ip_quality.sort.ai")
        case .riskScore: self.tr("ui.ip_quality.sort.risk")
        case .latency: self.tr("ui.ip_quality.sort.latency")
        case .unlockedCount: self.tr("ui.ip_quality.sort.unlocked")
        }
    }

    private var footerBar: some View {
        let recommendedNames = (self.currentAIReport?.recommendedRankings.map(\.nodeName) ?? [])
            .filter { self.succeededNodeNames.contains($0) }
        return HStack(spacing: T.space8) {
            if self.isMainProbeRunning || self.isRunningAIAdvisor {
                Button {
                    if self.isMainProbeRunning {
                        self.stopProbe()
                    } else {
                        self.stopAIAdvisor()
                    }
                } label: {
                    Label(self.tr("ui.ip_quality.stop"), systemImage: "stop.fill")
                }
                .appBorderedButtonStyle()
                .tint(self.nativeCritical)
            } else {
                Button {
                    self.startProbe(mode: .full)
                } label: {
                    Label(
                        self.tr(self.hasRunOnce ? "ui.batch_unlock.retest" : "ui.batch_unlock.start"),
                        systemImage: self.hasRunOnce ? "arrow.clockwise" : "play.fill")
                }
                .appBorderedButtonStyle(prominent: true)
                .disabled(!self.canStartProbe)
            }
            if self.showsScenarioRegenerateLink {
                Button(self.tr("ui.ip_quality.report.regenerate_scenario")) {
                    self.startAIAnalysis()
                }
                .buttonStyle(.link)
                .controlSize(.small)
                .disabled(self.isAnyProbeBusy || self.switchingNode != nil)
            }
            if !recommendedNames.isEmpty, !self.showsScenarioRegenerateLink {
                Button {
                    self.copyRecommended(recommendedNames)
                } label: {
                    Label(
                        self.tr("ui.ip_quality.copy_recommended", recommendedNames.count),
                        systemImage: "doc.on.doc")
                }
                .appBorderedButtonStyle()
                .disabled(!self.hasCurrentResults || self.isAnyProbeBusy || self.switchingNode != nil)
            }
            if self.hasCompleteBatch, self.succeededCount == 0, self.failedCount > 0 {
                Button(self.tr("ui.ip_quality.retry_failed", self.failedCount)) {
                    self.startProbe(mode: .retryFailed)
                }
                .appBorderedButtonStyle()
                .disabled(!self.canRetryFailed)
            }
            Spacer(minLength: 0)
            Button(self.tr("ui.action.close")) {
                self.stopAllTasks()
                self.dismiss()
            }
            .keyboardShortcut(self.isEnabled ? .cancelAction : nil)
            .appBorderedButtonStyle()
        }
    }

    private var payloadPreviewSheet: some View {
        let preview = self.payloadPreview
        let subtitle = preview.isRebuiltFromCurrentData
            ? self.tr(self.aiSettings.redactSensitiveData
                ? "ui.ai_advisor.redact_hint_on"
                : "ui.ai_advisor.redact_hint_off")
            : self.tr("ui.ip_quality.report.payload_snapshot_note")
        return ModalSheetContainer(
            title: self.tr("ui.ip_quality.report.payload_title"),
            subtitle: subtitle,
            symbol: "doc.text.magnifyingglass",
            width: 560,
            height: T.Sheet.tallHeight)
        {
            VStack(alignment: .leading, spacing: T.space8) {
                if preview.isRebuiltFromCurrentData {
                    SheetNote(
                        text: self.tr("ui.ip_quality.report.payload_rebuilt_note"),
                        tint: self.nativeInfo,
                        symbol: "arrow.clockwise")
                }
                ScrollView {
                    Text(verbatim: preview.text)
                        .font(.appMono(size: T.FontSize.micro))
                        .foregroundStyle(self.nativePrimaryLabel)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } footer: {
            HStack {
                Spacer(minLength: 0)
                Button(self.tr("ui.action.close")) {
                    self.showsPayloadPreview = false
                }
                .appBorderedButtonStyle()
            }
        }
    }

    private var payloadPreview: AIAdvisorPayloadPreview {
        AIAdvisorPayloadPreviewResolver.resolve(
            storedSnapshot: self.currentAIReport?.requestPayloadJSON,
            rebuild: { try self.aiPreviewJSON(redacted: self.aiSettings.redactSensitiveData) })
    }

    private func routeVerification(for nodeName: String) -> PostSwitchRouteVerification? {
        self.routeVerificationsByNode.values
            .filter { $0.expectedNode == nodeName && (self.selectedDestination == nil || $0.group == self.selectedDestination) }
            .max { $0.verifiedAt < $1.verifiedAt }
    }

    private func copyVerified(_ action: @escaping @MainActor () -> Void) {
        Task {
            let originalBatch = self.batch
            guard await self.verifyProviderVersions() else {
                if self.batch == originalBatch { self.verificationFailed = true }
                return
            }
            action()
        }
    }

    private func copyRecommended(_ nodes: [String]) {
        self.copyVerified {
            self.appViewModel.copyRecommendedIPQualityNodes(nodes)
        }
    }

    private func showPending(_ selection: BatchUnlockCandidateSelection) {
        self.skippedTimedOutCount = selection.skippedTimedOutCount
        self.progress = BatchIPQualityProgress(selection.nodes.enumerated().map { index, node in
            BatchIPQualityNodeItem(nodeName: node, orderIndex: index)
        })
    }

    private func show(_ result: BatchIPQualityHistory.Result) {
        self.batch = result.run
        self.includeIPv6 = result.run.scope.includeIPv6
        self.skipTimedOut = result.run.skipTimedOut
        self.progress = BatchIPQualityProgress(result.items)
        self.targetChecksByNode = result.targetChecksByNode
        self.deepInspectionsByNode = result.deepInspectionsByNode
        self.routeVerificationsByNode = result.routeVerificationsByNode
        self.skippedTimedOutCount = result.run.skippedCount
        self.hasRunOnce = true
        self.aiReport = result.aiReport
        self.aiError = nil
        self.aiPhase = .idle
        self.filter = .all
        self.searchQuery = ""
        self.expandedNodeName = nil
        self.sortOption = result.aiReport != nil ? .aiRecommended : .riskScore
        self.selectedDestination = self.defaultDestination(for: self.resolvedSource)
    }

    private func reloadResults() {
        self.stopAllTasks()
        self.selectedSource = self.resolvedSource
        self.selectedDestination = self.defaultDestination(for: self.resolvedSource)
        self.errorMessage = nil
        self.filter = .all
        self.searchQuery = ""
        self.expandedNodeName = nil
        self.verificationFailed = false
        self.aiError = nil
        self.aiPhase = .idle
        self.aiReport = nil
        if let result = self.lastCompleted {
            self.show(result)
        } else {
            self.batch = nil
            self.hasRunOnce = false
            self.targetChecksByNode = [:]
            self.deepInspectionsByNode = [:]
            self.routeVerificationsByNode = [:]
            self.aiReport = nil
            self.sortOption = .aiRecommended
            self.showPending(self.currentSelection)
        }
    }

    private func startProbe(mode: BatchIPQualityProbeMode) {
        let isPartial = mode == .retryFailed
        guard let source = self.resolvedSource,
              !isPartial || (self.hasCurrentResults && self.hasCompleteBatch && self.batch != nil)
        else { return }
        self.stopAllTasks()
        self.errorMessage = nil

        let selection = self.currentSelection
        let nodes: [String] = if isPartial {
            BatchIPQualityCandidateBuilder.retryNodes(from: self.items, candidates: selection.nodes)
        } else {
            selection.nodes
        }
        guard !nodes.isEmpty else {
            self.errorMessage = self.emptyNodesMessage
            return
        }

        let context: (probe: BatchIPQualityProbe, configData: Data, selectedNodes: [String: String])
        do {
            context = try self.appViewModel.makeBatchIPQualityContext()
        } catch let error as BatchAIUnlockError {
            self.errorMessage = self.errorText(for: error)
            return
        } catch {
            self.errorMessage = error.localizedDescription
            return
        }

        self.filter = .all
        self.searchQuery = ""
        self.expandedNodeName = nil
        self.verificationFailed = false
        self.aiError = nil
        self.aiReport = nil
        self.aiPhase = .idle
        if isPartial, let batch = self.batch {
            let subset = Set(nodes)
            for name in subset {
                self.targetChecksByNode.removeValue(forKey: name)
                self.deepInspectionsByNode.removeValue(forKey: name)
            }
            self.routeVerificationsByNode = self.routeVerificationsByNode.filter { !subset.contains($0.key.nodeName) }
            self.progress.resetForRetry(subset)
            self.batch = batch
        } else {
            self.targetChecksByNode = [:]
            self.deepInspectionsByNode = [:]
            self.routeVerificationsByNode = [:]
            self.selectedDestination = self.defaultDestination(for: source)
            self.sortOption = .aiRecommended
            self.batch = BatchIPQualityRun(
                model: self.appViewModel,
                source: source,
                selection: selection,
                skipTimedOut: self.skipTimedOut,
                includeIPv6: self.includeIPv6)
            self.showPending(selection)
        }
        self.isMainProbeRunning = true
        self.isStartingCore = true
        self.activeWorkerCount = 0
        self.hasRunOnce = true
        self.syncExternalRunningState()

        let concurrency = self.concurrency
        let includeIPv6 = self.includeIPv6
        let providerName = self.resolvedSource?.providerName
        let runID = self.probeRunID.renew()
        self.probeTask = Task {
            do {
                if isPartial, !(await self.verifyProviderVersions()) {
                    await MainActor.run {
                        self.probeRunID.ifCurrent(runID) {
                            self.verificationFailed = true
                            self.finishAsCancelled()
                        }
                    }
                    return
                }
                try Task.checkCancellation()
                try await context.probe.run(
                    configData: context.configData,
                    nodes: nodes,
                    selectedNodes: context.selectedNodes,
                    providerName: providerName,
                    includeIPv6: includeIPv6,
                    concurrency: concurrency)
                { event in
                    await MainActor.run {
                        self.probeRunID.ifCurrent(runID) { self.apply(event) }
                    }
                }
                await MainActor.run {
                    self.probeRunID.ifCurrent(runID) { self.finishProbeSuccess() }
                }
            } catch is CancellationError {
                await MainActor.run {
                    self.probeRunID.ifCurrent(runID) { self.finishAsCancelled() }
                }
            } catch let error as BatchAIUnlockError {
                await MainActor.run {
                    self.probeRunID.ifCurrent(runID) {
                        self.errorMessage = self.errorText(for: error)
                        self.finishAsCancelled()
                    }
                }
            } catch {
                await MainActor.run {
                    self.probeRunID.ifCurrent(runID) {
                        self.errorMessage = error.localizedDescription
                        self.finishAsCancelled()
                    }
                }
            }
        }
    }

    private func apply(_ event: BatchIPQualityEvent) {
        switch event {
        case .startingCore:
            self.isStartingCore = true
        case let .running(workerCount):
            self.isStartingCore = false
            self.activeWorkerCount = workerCount
        case let .nodeChecking(nodeName):
            self.progress.checking(nodeName)
        case let .nodeProfileCompleted(nodeName, outcome, elapsedMs):
            self.progress.applyProfile(nodeName, outcome: outcome, elapsedMs: elapsedMs)
        case let .nodeTargetCompleted(nodeName, target, record):
            var perNode = self.targetChecksByNode[nodeName] ?? [:]
            perNode[target] = record
            self.targetChecksByNode[nodeName] = perNode
        case let .nodeInspectionCompleted(nodeName, inspection):
            self.deepInspectionsByNode[nodeName] = inspection
        case let .nodeCompleted(nodeName, outcome, elapsedMs):
            guard let batch else { return }
            self.progress.complete(
                nodeName,
                outcome: outcome,
                elapsedMs: elapsedMs,
                targetChecksByNode: self.targetChecksByNode,
                deepInspectionsByNode: self.deepInspectionsByNode,
                run: batch,
                in: self.appViewModel)
        }
    }

    private func finishProbeSuccess() {
        self.isMainProbeRunning = false
        self.isStartingCore = false
        self.activeWorkerCount = 0
        self.probeTask = nil
        if let completed = self.lastCompleted, completed.run == self.batch {
            self.targetChecksByNode = completed.targetChecksByNode
            self.deepInspectionsByNode = completed.deepInspectionsByNode
            self.routeVerificationsByNode = completed.routeVerificationsByNode
        }
        self.syncExternalRunningState()
        self.autoStartAIAnalysisIfNeeded()
    }

    private func finishAsCancelled() {
        self.isMainProbeRunning = false
        self.isStartingCore = false
        self.probeTask = nil
        self.progress.cancel()
        if self.progress.completedCount == 0 {
            if let result = self.lastCompleted, !self.hasCompleteBatch {
                self.show(result)
            } else if self.lastCompleted == nil {
                self.hasRunOnce = false
                self.batch = nil
            }
        }
        self.syncExternalRunningState()
    }

    private func stopAllTasks() {
        self.stopProbe()
        self.stopNodeDetailTask()
        self.stopRouteVerificationTask()
        self.stopAIAdvisor()
        self.syncExternalRunningState()
    }

    private func stopProbe() {
        self.probeRunID.renew()
        self.probeTask?.cancel()
        self.probeTask = nil
        if self.isMainProbeRunning {
            self.finishAsCancelled()
        }
    }

    private func stopNodeDetailTask() {
        self.nodeDetailRunID.renew()
        self.nodeDetailTask?.cancel()
        self.clearNodeDetailState()
    }

    private func clearNodeDetailState() {
        self.nodeDetailTask = nil
        self.samplingStabilityNode = nil
        self.syncExternalRunningState()
    }

    private func stopRouteVerificationTask() {
        self.routeVerificationRunID.renew()
        self.routeVerificationTask?.cancel()
        self.clearRouteVerificationState()
    }

    private func clearRouteVerificationState() {
        self.routeVerificationTask = nil
        self.verifyingRouteNode = nil
        self.syncExternalRunningState()
    }

    private func refreshAIConfiguration() {
        let state = AIAdvisorSettings.configuredState(in: self.appViewModel.defaults)
        self.aiConfigured = state.configured
        self.aiSettings = AIAdvisorSettings(defaults: self.appViewModel.defaults)
    }

    private func autoStartAIAnalysisIfNeeded() {
        self.refreshAIConfiguration()
        guard BatchIPQualityAIAutoTrigger.shouldAutoGenerate(
            aiConfigured: self.aiConfigured,
            isCancelled: Task.isCancelled,
            validNodeCount: self.aiValidNodeCount,
            environmentValid: self.hasCompleteBatch && self.hasCurrentResults && !self.isMainProbeRunning)
        else { return }
        self.startAIAnalysis(auto: true)
    }

    private func startAIAnalysis(auto: Bool = false) {
        guard self.hasCurrentResults, self.hasCompleteBatch, let batch else { return }
        guard !self.isMainProbeRunning, self.switchingNode == nil else { return }
        guard self.samplingStabilityNode == nil, self.verifyingRouteNode == nil else { return }
        guard self.aiValidNodeCount > 0 else { return }
        self.refreshAIConfiguration()
        let settings = self.aiSettings
        guard let account = try? settings.keychainAccount() else {
            if !auto { self.aiShowsSettingsSheet = true }
            return
        }
        let apiKey = (try? AIAdvisorKeychain().read(account: account)) ?? ""
        guard settings.isConfigured(apiKey: apiKey) else {
            if !auto { self.aiShowsSettingsSheet = true }
            return
        }
        self.stopAIAdvisor()
        self.aiError = nil
        self.aiReport = nil
        let latencies = self.nodeLatencies
        let payload: AIAdvisorPayload
        do {
            payload = try self.buildAIAdvisorPayload(settings: settings, latencies: latencies)
        } catch let error as AIAdvisorError {
            self.aiError = error
            return
        } catch {
            self.aiError = .payloadEncodingFailed
            return
        }
        let session = self.appViewModel.controllerSessionID
        let runID = self.aiAdvisorRunID.renew()
        self.aiPhase = .packaging
        self.aiAdvisorTask = Task {
            _ = await self.performAIAnalysis(
                payload: payload,
                settings: settings,
                apiKey: apiKey,
                batch: batch,
                session: session,
                runID: runID,
                latencies: latencies)
            await MainActor.run {
                self.aiAdvisorRunID.ifCurrent(runID) {
                    self.aiAdvisorTask = nil
                    self.syncExternalRunningState()
                }
            }
        }
        self.syncExternalRunningState()
    }

    @MainActor
    private func performAIAnalysis(
        payload: AIAdvisorPayload,
        settings: AIAdvisorSettings,
        apiKey: String,
        batch: BatchIPQualityRun,
        session: UUID,
        runID: UUID,
        latencies: [String: Int]) async -> Bool
    {
        guard self.aiAdvisorRunID.isCurrent(runID), !Task.isCancelled else {
            self.finishAIAdvisorPhase(runID: runID)
            return false
        }
        self.aiPhase = .packaging
        let route = settings.networkRoute
        let endpoint: AIAdvisorProxyEndpoint?
        if route == .activeProxy {
            if self.appViewModel.isRemoteTarget {
                self.aiError = .activeProxyRemoteUnsupported
                self.finishAIAdvisorPhase(runID: runID)
                return false
            }
            guard let resolved = await self.appViewModel.resolveAIAdvisorProxyEndpoint() else {
                self.aiError = .activeProxyUnavailable
                self.finishAIAdvisorPhase(runID: runID)
                return false
            }
            endpoint = resolved
        } else {
            endpoint = nil
        }
        guard self.aiAdvisorRunID.isCurrent(runID), !Task.isCancelled else {
            self.finishAIAdvisorPhase(runID: runID)
            return false
        }
        self.aiPhase = .requesting(startedAt: Date())
        do {
            let service = AIAdvisorService()
            let report = try await service.analyze(
                payload: payload,
                settings: settings,
                apiKey: apiKey,
                route: route,
                proxyEndpoint: endpoint)
            guard !Task.isCancelled,
                  self.aiAdvisorRunID.isCurrent(runID),
                  self.batch == batch,
                  self.appViewModel.isCurrentControllerSession(session)
            else {
                self.finishAIAdvisorPhase(runID: runID)
                return false
            }
            self.aiPhase = .parsing
            guard let saved = self.appViewModel.ipQualityHistory.saveAIReport(
                report,
                for: batch,
                latencies: latencies)
            else {
                self.aiError = .invalidResponse
                self.finishAIAdvisorPhase(runID: runID)
                return false
            }
            self.aiReport = saved
            self.aiError = nil
            self.finishAIAdvisorPhase(runID: runID)
            return true
        } catch is CancellationError {
            self.finishAIAdvisorPhase(runID: runID)
            return false
        } catch let error as AIAdvisorError {
            if self.aiAdvisorRunID.isCurrent(runID) {
                if error != .cancelled { self.aiError = error }
                self.finishAIAdvisorPhase(runID: runID)
            }
            return false
        } catch {
            if self.aiAdvisorRunID.isCurrent(runID) {
                self.aiError = .networkUnreachable
                self.finishAIAdvisorPhase(runID: runID)
            }
            return false
        }
    }

    @MainActor
    private func finishAIAdvisorPhase(runID: UUID) {
        guard self.aiAdvisorRunID.isCurrent(runID) else { return }
        self.aiPhase = .idle
        self.syncExternalRunningState()
    }

    private func stopAIAdvisor() {
        self.aiAdvisorRunID.renew()
        self.aiAdvisorTask?.cancel()
        self.aiAdvisorTask = nil
        self.aiPhase = .idle
        self.syncExternalRunningState()
    }

    private func switchAIProxyRouteAndRetry() {
        var settings = AIAdvisorSettings(defaults: self.appViewModel.defaults)
        settings.networkRoute = .activeProxy
        settings.save(to: self.appViewModel.defaults)
        self.refreshAIConfiguration()
        self.startAIAnalysis()
    }

    private func copyAIReport(_ report: AIAdvisorReport) {
        let language = self.language
        var lines: [String] = []
        lines.append(L10n.t("ui.ai_advisor.report.title", language: language))
        lines.append(L10n.t(
            "ui.ai_advisor.report.scenario",
            language: language,
            L10n.t(report.scenario.titleKey, language: language)))
        lines.append(L10n.t(
            "ui.ai_advisor.report.model",
            language: language,
            report.model,
            report.createdAt.formatted(date: .numeric, time: .shortened)))
        if report.isFallback {
            lines.append(L10n.t("ui.ai_advisor.report.fallback", language: language))
            if let text = report.fallbackText, !text.isEmpty {
                lines.append(text)
            }
        } else {
            lines.append(L10n.t("ui.ai_advisor.report.summary", language: language, report.summary))
            if let gap = report.dataGapSuggestion, !gap.isEmpty {
                lines.append(L10n.t("ui.ai_advisor.report.data_gap", language: language, gap))
            }
            for (index, item) in report.rankings.enumerated() {
                let tier = L10n.t(item.tier.titleKey, language: language)
                lines.append("#\(index + 1) \(item.nodeName) [\(tier)] — \(item.headline)")
                if !item.highlights.isEmpty {
                    lines.append("  + " + item.highlights.joined(separator: "; "))
                }
                if !item.cautions.isEmpty {
                    lines.append("  ! " + item.cautions.joined(separator: "; "))
                }
                if !item.detail.isEmpty {
                    lines.append("  " + item.detail)
                }
            }
        }
        let text = lines.joined(separator: "\n")
        self.copyVerified {
            self.appViewModel.copyDiagnosticSummary(text)
        }
    }

    private func aiPreviewJSON(redacted: Bool) throws -> String {
        guard !self.items.isEmpty else {
            return try AIAdvisorPayloadBuilder.samplePayload(redacted: redacted).jsonText
        }
        return try AIAdvisorPayloadBuilder.build(
            items: self.items,
            distribution: self.distribution,
            sharedIPCounts: self.sharedIPCounts,
            latencies: self.nodeLatencies,
            targetChecksByNode: self.targetChecksByNode,
            deepInspectionsByNode: self.deepInspectionsByNode,
            routeVerificationsByNode: self.routeVerificationsByNode,
            scenario: self.aiScenario,
            userHint: self.aiUserHint,
            redactSensitiveData: redacted).jsonText
    }

    private func buildAIAdvisorPayload(settings: AIAdvisorSettings, latencies: [String: Int]) throws -> AIAdvisorPayload {
        try AIAdvisorPayloadBuilder.build(
            items: self.items,
            distribution: self.distribution,
            sharedIPCounts: self.sharedIPCounts,
            latencies: latencies,
            targetChecksByNode: self.targetChecksByNode,
            deepInspectionsByNode: self.deepInspectionsByNode,
            routeVerificationsByNode: self.routeVerificationsByNode,
            scenario: self.aiScenario,
            userHint: self.aiUserHint,
            redactSensitiveData: settings.redactSensitiveData)
    }

    private func runStabilityCheck(for nodeName: String) {
        guard !self.isRunningAIAdvisor else { return }
        guard self.hasCurrentResults, self.hasCompleteBatch, let batch else { return }
        self.stopNodeDetailTask()
        self.errorMessage = nil

        let context: (probe: NodeDeepInspectionProbe, configData: Data, selectedNodes: [String: String])
        do {
            context = try self.appViewModel.makeNodeDeepInspectionContext()
        } catch let error as BatchAIUnlockError {
            self.errorMessage = self.errorText(for: error)
            return
        } catch {
            self.errorMessage = error.localizedDescription
            return
        }

        self.samplingStabilityNode = nodeName
        let providerName = self.resolvedSource?.providerName
        let includeIPv6 = self.includeIPv6
        let fallbackReport = self.items.first { $0.nodeName == nodeName }?.status.report
        let runID = self.nodeDetailRunID.renew()

        self.nodeDetailTask = Task {
            do {
                guard await self.verifyProviderVersions() else {
                    self.nodeDetailRunID.ifCurrent(runID) {
                        self.verificationFailed = true
                        self.clearNodeDetailState()
                    }
                    return
                }
                try Task.checkCancellation()
                let stability = try await context.probe.sampleStability(
                    configData: context.configData,
                    nodeName: nodeName,
                    selectedNodes: context.selectedNodes,
                    providerName: providerName,
                    includeIPv6: includeIPv6)
                await MainActor.run {
                    self.nodeDetailRunID.ifCurrent(runID) {
                        if var existing = self.deepInspectionsByNode[nodeName] {
                            existing.stability = stability
                            self.deepInspectionsByNode[nodeName] = existing
                            self.appViewModel.ipQualityHistory.saveStability(stability, for: nodeName, in: batch)
                        } else {
                            let minimal = NodeDeepInspectionReport(
                                nodeName: nodeName,
                                inspectedAt: Date(),
                                primaryIPv4: fallbackReport?.ipv4,
                                primaryIPv6: fallbackReport?.ipv6,
                                alternateEgressIP: fallbackReport?.alternateEgressIP,
                                providerEvidences: [],
                                hasTypeConflict: false,
                                hasGeoProviderConflict: false,
                                rirBroadcastCountryMismatch: nil,
                                ripestat: nil,
                                ptrHostname: nil,
                                dualStack: nil,
                                stability: stability)
                            self.deepInspectionsByNode[nodeName] = minimal
                            self.appViewModel.ipQualityHistory.saveDeepInspection(minimal, for: nodeName, in: batch)
                        }
                        self.clearNodeDetailState()
                    }
                }
            } catch is CancellationError {
                await MainActor.run {
                    self.nodeDetailRunID.ifCurrent(runID) { self.clearNodeDetailState() }
                }
            } catch let error as NodeDeepInspectionError {
                await MainActor.run {
                    self.nodeDetailRunID.ifCurrent(runID) {
                        self.errorMessage = self.inspectionErrorText(for: error)
                        self.clearNodeDetailState()
                    }
                }
            } catch let error as BatchAIUnlockError {
                await MainActor.run {
                    self.nodeDetailRunID.ifCurrent(runID) {
                        self.errorMessage = self.errorText(for: error)
                        self.clearNodeDetailState()
                    }
                }
            } catch {
                await MainActor.run {
                    self.nodeDetailRunID.ifCurrent(runID) {
                        self.errorMessage = error.localizedDescription
                        self.clearNodeDetailState()
                    }
                }
            }
        }
        self.syncExternalRunningState()
    }

    private func verifyPostSwitchRoute(for nodeName: String, group: String, domain: String) {
        guard !self.isRunningAIAdvisor else { return }
        guard self.verifyingRouteNode == nil, self.hasCurrentResults, self.hasCompleteBatch, let batch else { return }
        self.stopRouteVerificationTask()
        self.verifyingRouteNode = nodeName
        let runID = self.routeVerificationRunID.renew()
        self.routeVerificationTask = Task {
            defer {
                self.routeVerificationRunID.ifCurrent(runID) {
                    self.clearRouteVerificationState()
                }
            }
            guard await self.verifyProviderVersions(),
                  !Task.isCancelled,
                  self.batch == batch,
                  self.proxyStore.groupSelections[group] == nodeName
            else {
                self.routeVerificationRunID.ifCurrent(runID) {
                    if self.batch == batch, !self.hasCurrentResults {
                        self.verificationFailed = true
                    }
                }
                return
            }
            let outcome = await self.appViewModel.testDomainRoute(domain)
            guard !Task.isCancelled else { return }
            let verification = PostSwitchRouteVerification(
                domain: domain,
                group: group,
                expectedNode: nodeName,
                outcome: outcome,
                verifiedAt: Date())
            await MainActor.run {
                self.routeVerificationRunID.ifCurrent(runID) {
                    guard self.batch == batch,
                          self.hasCurrentResults,
                          self.proxyStore.groupSelections[group] == nodeName
                    else { return }
                    let key = PostSwitchRouteVerificationKey(
                        group: verification.group,
                        nodeName: nodeName,
                        domain: verification.domain)
                    self.routeVerificationsByNode[key] = verification
                    self.appViewModel.ipQualityHistory.saveRouteVerification(verification, for: nodeName, in: batch)
                }
            }
        }
        self.syncExternalRunningState()
    }

    private func switchToNode(_ nodeName: String, group: String) {
        guard self.switchingNode == nil, let session = self.batch?.session else { return }
        self.switchingNode = nodeName
        Task {
            defer { self.switchingNode = nil }
            let originalBatch = self.batch
            guard await self.verifyProviderVersions() else {
                if self.batch == originalBatch { self.verificationFailed = true }
                return
            }
            guard self.selectedDestination == group,
                  self.appViewModel.isCurrentControllerSession(session),
                  self.destinations.contains(where: { $0.id == group && $0.eligible.contains(nodeName) })
            else { return }
            self.errorMessage = nil
            await self.appViewModel.switchProxy(group: group, target: nodeName)
            if self.appViewModel.isCurrentControllerSession(session), self.proxyStore.groupSelections[group] != nodeName {
                self.errorMessage = self.tr("ui.batch_unlock.switch_unconfirmed", group, nodeName)
            }
        }
    }

    private func inspectionErrorText(for error: NodeDeepInspectionError) -> String {
        switch error {
        case .proxyUnavailable: self.tr("ui.sites.proxy_unavailable")
        case .proxyAuthRequired: self.tr("ui.sites.proxy_auth_required")
        case .noEgressObserved: self.tr("ui.batch_ip_quality.detail.no_egress")
        }
    }

    private func errorText(for error: BatchAIUnlockError) -> String {
        switch error {
        case .remoteTargetUnsupported:
            self.tr("ui.batch_ip_quality.error.remote_unsupported")
        case .coreBinaryUnavailable:
            self.tr("ui.batch_unlock.error.binary_unavailable")
        case .configUnavailable:
            self.tr("ui.batch_unlock.error.config_unavailable")
        case .noTestableNodes:
            self.emptyNodesMessage
        case .routeSelectionMismatch:
            self.tr("ui.batch_unlock.error.route_selection_mismatch")
        case .probeStalled:
            self.tr("ui.batch_unlock.error.stalled")
        case let .probeStartupFailed(detail):
            self.tr("ui.batch_unlock.error.startup_failed", detail)
        }
    }
}
