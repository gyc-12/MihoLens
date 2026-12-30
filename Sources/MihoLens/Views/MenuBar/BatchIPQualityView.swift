import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct BatchIPQualityView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @EnvironmentObject var proxyStore: ProxyStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isEnabled) private var isEnabled

    @State private var selectedSource: BatchUnlockSource?
    @Binding var isRunning: Bool
    @State private var skipTimedOut: Bool = true
    @State private var includeIPv6: Bool = true
    @State private var filter: BatchIPQualityFilter = .all
    @State private var searchQuery: String = ""

    @State private var items: [BatchIPQualityNodeItem] = []
    @State private var probeIndices: [String: Int] = [:]
    @State private var retryBackup: [String: BatchIPQualityStatus] = [:]
    @State private var skippedTimedOutCount: Int = 0
    @State private var isStartingCore: Bool = false
    @State private var activeWorkerCount: Int = 0
    @State private var hasRunOnce: Bool = false
    @State private var errorMessage: String?
    @State private var switchingNode: String?
    @State private var selectedDestination: String?
    @State private var batch: BatchIPQualityRun?
    @AppStorage("miholens.ip_quality.concurrency") private var storedConcurrency = BatchIPQualityProbe.defaultConcurrency

    private var concurrency: Int {
        min(BatchIPQualityProbe.maxConcurrency, max(1, self.storedConcurrency))
    }

    @State private var probeTask: Task<Void, Never>?
    @State private var probeRunID = BatchProbeRunID()

    init(initialSource: BatchUnlockSource?, isRunning: Binding<Bool>) {
        self._selectedSource = State(initialValue: initialSource)
        self._isRunning = isRunning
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

    private var hasCurrentResults: Bool {
        guard let batch else { return false }
        return batch.providers.source == self.resolvedSource
            && batch.skipTimedOut == self.skipTimedOut
            && batch.scope.includeIPv6 == self.includeIPv6
            && batch.isCurrent(in: self.appViewModel)
    }

    private func verifyProviderVersions() async -> Bool {
        guard self.hasCurrentResults, let batch else { return false }
        let snapshot = batch.providers
        let scope = batch.scope
        guard let client = try? self.appViewModel.clientOrThrow(),
              let summary: ProviderSummary = try? await client.request(.proxyProviders),
              !Task.isCancelled, self.appViewModel.apiClient === client, self.hasCurrentResults,
              self.batch == batch else { return false }
        let current = self.appViewModel.visibleRuntimeProviders(summary.providers)
        guard snapshot.matches(current) else {
            self.appViewModel.publishRuntimeProxyProviders(summary.providers)
            return false
        }
        if !scope.selectedRoutes.isEmpty {
            guard let groups: ProxyGroupsResponse = try? await client.request(.proxies),
                  !Task.isCancelled, self.appViewModel.apiClient === client, self.hasCurrentResults,
                  self.batch == batch,
                  scope.matchesRuntimeSelections(groups.proxies)
            else { return false }
        }
        return true
    }

    private var succeededNodeNames: Set<String> {
        Set(self.items.filter { $0.status.isSucceeded }.map(\.nodeName))
    }

    private var destinations: [BatchUnlockDestination] {
        guard self.hasCurrentResults, self.appViewModel.processManager.isRunning else { return [] }
        return BatchUnlockDestination.choices(
            groups: self.groups,
            source: self.resolvedSource,
            providers: self.proxyStore.proxyProvidersDetail,
            eligibleNodeNames: self.succeededNodeNames)
    }

    private var filteredItems: [BatchIPQualityNodeItem] {
        let matches = self.items.filter { item in
            guard self.filter.matches(item.status) else { return false }
            return BatchIPQualityCandidateBuilder.matchesSearch(item, query: self.searchQuery)
        }
        return BatchIPQualityCandidateBuilder.sortedItems(matches)
    }

    private var sharedIPCounts: [String: Int] {
        BatchIPQualityCandidateBuilder.sharedIPCounts(from: self.items)
    }

    private var completedCount: Int {
        self.items.filter { $0.status.isFinished }.count
    }

    private var succeededCount: Int {
        self.items.filter { $0.status.isSucceeded }.count
    }

    private var lowRiskCount: Int {
        self.items.filter { BatchIPQualityFilter.lowRisk.matches($0.status) }.count
    }

    private var residentialCount: Int {
        self.items.filter { BatchIPQualityFilter.residential.matches($0.status) }.count
    }

    private var nativeCount: Int {
        self.items.filter { BatchIPQualityFilter.native.matches($0.status) }.count
    }

    private var elevatedRiskCount: Int {
        self.items.filter { BatchIPQualityFilter.elevatedRisk.matches($0.status) }.count
    }

    private var ipv6Count: Int {
        self.items.filter { BatchIPQualityFilter.hasIPv6.matches($0.status) }.count
    }

    private var failedCount: Int {
        self.items.filter { $0.status.isFailure }.count
    }

    private var lowRiskNodeNames: [String] {
        BatchIPQualityCandidateBuilder.lowRiskNodeNames(from: self.items)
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

    var body: some View {
        ModalSheetPage {
            VStack(alignment: .leading, spacing: T.space12) {
                self.controlsCard
                if let errorMessage {
                    SheetNote(
                        text: errorMessage,
                        tint: self.nativeCritical.opacity(T.Opacity.solid),
                        symbol: "exclamationmark.triangle")
                        .appSectionCard(padding: T.space10)
                }
                if self.isRunning || self.hasRunOnce || !self.items.isEmpty {
                    self.resultsCard
                } else {
                    self.readyOverviewCard
                }
            }
        } footer: {
            HStack(spacing: T.space8) {
                if self.isRunning {
                    Button {
                        self.stopProbe()
                    } label: {
                        Label(self.tr("ui.batch_unlock.stop"), systemImage: "stop.fill")
                    }
                    .appBorderedButtonStyle()
                    .tint(self.nativeCritical)
                } else {
                    Button {
                        self.startProbe()
                    } label: {
                        Label(
                            self.tr(self.hasRunOnce ? "ui.batch_unlock.retest" : "ui.batch_unlock.start"),
                            systemImage: self.hasRunOnce ? "arrow.clockwise" : "play.fill")
                    }
                    .appBorderedButtonStyle(prominent: true)
                    .disabled(!self.canStartProbe)
                }

                if self.hasCurrentResults && self.lowRiskCount > 0 {
                    Button {
                        Task {
                            let originalBatch = self.batch
                            guard await self.verifyProviderVersions() else {
                                if self.batch == originalBatch { self.batch = nil }
                                return
                            }
                            self.appViewModel.copyIPQualityNodes(self.lowRiskNodeNames)
                        }
                    } label: {
                        Label(
                            self.tr("ui.batch_ip_quality.copy_clean", self.lowRiskCount),
                            systemImage: "doc.on.doc")
                    }
                    .appBorderedButtonStyle()
                }

                Spacer(minLength: 0)

                Button(self.tr("ui.action.close")) {
                    self.stopProbe()
                    self.dismiss()
                }
                .keyboardShortcut(self.isEnabled ? .cancelAction : nil)
                .appBorderedButtonStyle()
            }
        }
        .onAppear {
            self.selectedSource = self.resolvedSource
            self.reloadResults(restoreOptions: true)
        }
        .onChange(of: self.resolvedSource) { _ in self.reloadResults(restoreOptions: true) }
        .onChange(of: self.skipTimedOut) { _ in self.reloadResults() }
        .onChange(of: self.includeIPv6) { _ in self.reloadResults() }
        .onDisappear {
            self.stopProbe()
            self.batch = nil
        }
    }

    private var canStartProbe: Bool {
        self.appViewModel.canRunBatchAIUnlock
            && self.switchingNode == nil
            && self.resolvedSource != nil
            && !self.currentSelection.nodes.isEmpty
    }

    private var sourcePicker: some View {
        VStack(alignment: .leading, spacing: T.space4) {
            Text(self.tr(self.resolvedSource?.providerName != nil
                ? "ui.batch_unlock.provider_label"
                : "ui.batch_unlock.group_label"))
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(.secondary)
            if let source = self.resolvedSource {
                Picker("", selection: Binding<BatchUnlockSource>(
                    get: { source },
                    set: { self.selectedSource = $0 }))
                {
                    if !self.availableProviders.isEmpty && !self.groups.isEmpty {
                        Section(self.tr("ui.section.proxy_providers")) {
                            ForEach(self.availableProviders, id: \.self) { providerName in
                                Text(verbatim: providerName).tag(BatchUnlockSource.provider(providerName))
                            }
                        }
                        Section(self.tr("ui.section.proxy_groups")) {
                            ForEach(self.groups, id: \.name) { item in
                                Text(verbatim: item.name).tag(BatchUnlockSource.group(item.name))
                            }
                        }
                    } else if !self.availableProviders.isEmpty {
                        ForEach(self.availableProviders, id: \.self) { providerName in
                            Text(verbatim: providerName).tag(BatchUnlockSource.provider(providerName))
                        }
                    } else {
                        ForEach(self.groups, id: \.name) { item in
                            Text(verbatim: item.name).tag(BatchUnlockSource.group(item.name))
                        }
                    }
                }
                .labelsHidden()
                .disabled(self.isRunning || self.switchingNode != nil)
            } else {
                Text(self.tr("ui.empty.proxy_groups"))
                    .font(.app(size: T.FontSize.callout))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var controlsCard: some View {
        VStack(alignment: .leading, spacing: T.space10) {
            HStack(alignment: .bottom, spacing: T.space12) {
                self.sourcePicker
                VStack(alignment: .leading, spacing: T.space4) {
                    Text(self.tr("ui.batch_ip_quality.concurrency"))
                        .font(.app(size: T.FontSize.caption, weight: .medium))
                        .foregroundStyle(.secondary)
                    Picker(self.tr("ui.batch_ip_quality.concurrency"), selection: Binding(
                        get: { self.concurrency }, set: { self.storedConcurrency = $0 })) {
                        ForEach(1...BatchIPQualityProbe.maxConcurrency, id: \.self) { count in
                            Text(verbatim: String(count)).tag(count)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 76)
                    .disabled(self.isRunning || self.switchingNode != nil)
                }
                .fixedSize()
            }

            Divider().opacity(0.4)

            HStack(spacing: T.space10) {
                Toggle(isOn: self.$skipTimedOut) {
                    Text(self.tr("ui.batch_unlock.skip_timed_out"))
                        .font(.app(size: T.FontSize.callout, weight: .medium))
                }
                .toggleStyle(.checkbox)
                .disabled(self.isRunning || self.switchingNode != nil)

                Toggle(isOn: self.$includeIPv6) {
                    Text(self.tr("ui.batch_ip_quality.include_ipv6"))
                        .font(.app(size: T.FontSize.callout, weight: .medium))
                }
                .toggleStyle(.checkbox)
                .disabled(self.isRunning || self.switchingNode != nil)

                if self.skippedTimedOutCount > 0 {
                    SemanticTag(
                        text: self.tr("ui.batch_unlock.skipped_count", self.skippedTimedOutCount),
                        tint: self.nativeWarning,
                        monospaced: false)
                }

                Spacer(minLength: 0)

                Text(self.tr("ui.batch_unlock.node_count", self.hasRunOnce ? self.items.count : self.currentSelection.nodes.count))
                    .font(.appMono(size: T.FontSize.caption, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            if let unavailableKey = self.appViewModel.batchAIUnlockUnavailableReasonKey {
                SheetNote(
                    text: self.tr(unavailableKey == "ui.batch_unlock.error.remote_unsupported"
                        ? "ui.batch_ip_quality.error.remote_unsupported"
                        : unavailableKey),
                    tint: self.nativeWarning,
                    symbol: "exclamationmark.triangle")
            } else {
                SheetNote(
                    text: self.tr("ui.batch_ip_quality.note"),
                    tint: self.nativeInfo,
                    symbol: "lock.shield")
                if self.concurrency > BatchIPQualityProbe.defaultConcurrency {
                    SheetNote(text: self.tr("ui.batch_ip_quality.concurrency_warning"),
                              tint: self.nativeWarning, symbol: "exclamationmark.triangle")
                }
            }
        }
        .appSectionCard(padding: T.space12)
    }

    private var readyOverviewCard: some View {
        VStack(alignment: .leading, spacing: T.space6) {
            AppSectionHeader(self.tr("ui.batch_unlock.results_title"), count: "0")
            Text(self.emptyNodesMessage)
                .font(.app(size: T.FontSize.callout))
                .foregroundStyle(.secondary)
        }
        .appSectionCard(padding: T.space12)
    }

    private var resultsCard: some View {
        let choices = self.destinations
        let destination = choices.first { $0.id == self.selectedDestination }
        let rows = self.filteredItems
        let sharedCounts = self.sharedIPCounts
        return VStack(alignment: .leading, spacing: T.space8) {
            HStack(spacing: T.space8) {
                AppSectionHeader(
                    self.tr("ui.batch_unlock.results_title"),
                    count: "\(self.completedCount)/\(self.items.count)")
                {
                    if self.isRunning {
                        HStack(spacing: T.space4) {
                            ProgressView().controlSize(.mini)
                            Text(self.isStartingCore
                                ? self.tr("ui.batch_unlock.starting_core")
                                : self.tr("ui.batch_unlock.running_workers", self.activeWorkerCount))
                                .font(.app(size: T.FontSize.caption, weight: .medium))
                                .foregroundStyle(self.nativeInfo)
                        }
                    } else if self.failedCount > 0 {
                        Button(self.tr("ui.batch_ip_quality.retry_failed", self.failedCount)) {
                            self.startProbe(retryOnly: true)
                        }
                        .buttonStyle(.link)
                        .controlSize(.small)
                        .disabled(!self.canStartProbe || !self.hasCurrentResults)
                    }
                }
            }

            if !self.isRunning, let batch, self.completedCount == self.items.count {
                Label(self.tr("ui.batch_ip_quality.batch_time", batch.startedAt.formatted(date: .numeric, time: .shortened)),
                      systemImage: "clock")
                    .font(.app(size: T.FontSize.caption))
                    .foregroundStyle(.secondary)
            }

            if self.isRunning || self.hasRunOnce {
                ProgressView(value: Double(self.completedCount), total: Double(max(1, self.items.count)))
                    .progressViewStyle(.linear)
                    .tint(self.lowRiskCount > 0 ? self.nativePositive : self.nativeInfo)
            }

            if self.hasRunOnce && !self.hasCurrentResults {
                SheetNote(text: self.tr("ui.batch_unlock.stale"), tint: self.nativeWarning)
            } else if self.succeededCount > 0 {
                if choices.isEmpty {
                    SheetNote(text: self.tr("ui.batch_ip_quality.no_destination"))
                } else {
                    Picker(self.tr("ui.batch_unlock.destination"), selection: Binding(
                        get: { destination?.id }, set: { self.selectedDestination = $0 })) {
                        Text(self.tr("ui.batch_unlock.choose_destination")).tag(nil as String?)
                        ForEach(choices) { choice in
                            Text(verbatim: "\(choice.id) (\(choice.eligible.count))").tag(Optional(choice.id))
                        }
                    }
                    .controlSize(.small)
                    .disabled(self.switchingNode != nil)
                }
            }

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
                        title: self.tr("ui.batch_ip_quality.filter.residential"),
                        count: self.residentialCount,
                        selected: self.filter == .residential) { self.filter = .residential }
                    self.filterChip(
                        title: self.tr("ui.batch_ip_quality.filter.native"),
                        count: self.nativeCount,
                        selected: self.filter == .native) { self.filter = .native }
                    self.filterChip(
                        title: self.tr("ui.batch_ip_quality.filter.elevated_risk"),
                        count: self.elevatedRiskCount,
                        selected: self.filter == .elevatedRisk) { self.filter = .elevatedRisk }
                    if self.includeIPv6 || self.ipv6Count > 0 {
                        self.filterChip(
                            title: "IPv6",
                            count: self.ipv6Count,
                            selected: self.filter == .hasIPv6) { self.filter = .hasIPv6 }
                    }
                    self.filterChip(
                        title: self.tr("ui.batch_ip_quality.filter.failed"),
                        count: self.failedCount,
                        selected: self.filter == .failed) { self.filter = .failed }
                }
            }

            if self.items.count > 6 {
                self.filterTextField(self.tr("ui.batch_ip_quality.search_placeholder"), text: self.$searchQuery)
            }

            if rows.isEmpty {
                HStack(spacing: T.space8) {
                    Text(self.tr("ui.batch_unlock.empty_filtered"))
                        .font(.app(size: T.FontSize.callout))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if self.filter != .all || !self.searchQuery.isEmpty {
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
                LazyVStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                        let sharedCount = item.status.report.flatMap {
                            BatchIPQualityProbe.canonicalIP($0.primaryIP).flatMap { sharedCounts[$0] }
                        } ?? 0
                        BatchIPQualityResultRow(
                            item: item,
                            sharedIPCount: sharedCount,
                            isCurrentSelection: item.nodeName == destination?.current,
                            canSwitch: destination?.eligible.contains(item.nodeName) == true,
                            switchBusy: self.switchingNode != nil,
                            isSwitching: self.switchingNode == item.nodeName,
                            showsDivider: index < rows.count - 1)
                        {
                            if let destination { self.switchToNode(item.nodeName, group: destination.id) }
                        }
                    }
                }
            }
        }
        .appSectionCard(padding: T.space12)
    }

    private func reloadResults(restoreOptions: Bool = false) {
        self.stopProbe()
        self.selectedDestination = self.currentGroup?.name
        self.errorMessage = nil
        self.filter = .all
        self.searchQuery = ""
        if let source = self.resolvedSource,
           let result = self.appViewModel.ipQualityHistory.result(for: source, in: self.appViewModel),
           restoreOptions || (self.includeIPv6 == result.run.scope.includeIPv6 && self.skipTimedOut == result.run.skipTimedOut) {
            self.includeIPv6 = result.run.scope.includeIPv6
            self.skipTimedOut = result.run.skipTimedOut
            self.batch = result.run
            self.items = result.items
            self.skippedTimedOutCount = result.run.skippedCount
            self.hasRunOnce = true
        } else {
            self.batch = nil
            self.hasRunOnce = false
            self.syncPendingItemsFromSelection()
        }
    }

    private func syncPendingItemsFromSelection() {
        let selection = self.currentSelection
        self.skippedTimedOutCount = selection.skippedTimedOutCount
        self.items = selection.nodes.enumerated().map { idx, node in
            BatchIPQualityNodeItem(nodeName: node, orderIndex: idx, status: .pending)
        }
    }

    private func startProbe(retryOnly: Bool = false) {
        guard let source = self.resolvedSource, !retryOnly || self.hasCurrentResults else { return }
        self.stopProbe()
        self.errorMessage = nil

        let selection = self.currentSelection
        let nodes = retryOnly
            ? BatchIPQualityCandidateBuilder.retryNodes(from: self.items, candidates: selection.nodes)
            : selection.nodes
        self.skippedTimedOutCount = selection.skippedTimedOutCount
        guard !nodes.isEmpty else {
            if !retryOnly { self.items = [] }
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

        if retryOnly {
            let retry = Set(nodes)
            for index in self.items.indices where retry.contains(self.items[index].nodeName) {
                self.retryBackup[self.items[index].nodeName] = self.items[index].status
                self.items[index].status = .pending
            }
            self.filter = .all
            self.searchQuery = ""
        } else {
            self.batch = BatchIPQualityRun(model: self.appViewModel, source: source, selection: selection,
                                           skipTimedOut: self.skipTimedOut, includeIPv6: self.includeIPv6)
            self.items = nodes.enumerated().map { idx, node in
                BatchIPQualityNodeItem(nodeName: node, orderIndex: idx, status: .pending)
            }
        }
        self.probeIndices = Dictionary(self.items.enumerated().map { ($0.element.nodeName, $0.offset) },
                                       uniquingKeysWith: { first, _ in first })
        self.isRunning = true
        self.isStartingCore = true
        self.activeWorkerCount = 0
        self.hasRunOnce = true

        let concurrency = self.concurrency
        let includeIPv6 = self.includeIPv6
        let providerName = self.resolvedSource?.providerName
        let runID = self.probeRunID.renew()
        self.probeTask = Task {
            do {
                if retryOnly, !(await self.verifyProviderVersions()) {
                    self.probeRunID.ifCurrent(runID) {
                        self.batch = nil
                        self.finishAsCancelled()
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
                    self.probeRunID.ifCurrent(runID) {
                        if self.hasCurrentResults, let batch = self.batch {
                            self.appViewModel.ipQualityHistory.save(self.items, for: batch)
                        }
                        self.isRunning = false
                        self.isStartingCore = false
                        self.retryBackup = [:]
                        self.probeTask = nil
                    }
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

    private func stopProbe() {
        self.probeRunID.renew()
        self.probeTask?.cancel()
        self.probeTask = nil
        if self.isRunning {
            self.finishAsCancelled()
        }
    }

    private func finishAsCancelled() {
        self.isRunning = false
        self.isStartingCore = false
        self.probeTask = nil
        for idx in self.items.indices where !self.items[idx].status.isFinished {
            let name = self.items[idx].nodeName
            self.items[idx].status = self.retryBackup[name] ?? .pending
        }
        self.retryBackup = [:]
    }

    private func apply(_ event: BatchIPQualityEvent) {
        switch event {
        case .startingCore:
            self.isStartingCore = true
        case let .running(workerCount):
            self.isStartingCore = false
            self.activeWorkerCount = workerCount
        case let .nodeChecking(nodeName):
            if let idx = self.probeIndices[nodeName], self.items.indices.contains(idx), self.items[idx].nodeName == nodeName {
                self.items[idx].status = .checking
            }
        case let .nodeCompleted(nodeName, outcome, elapsedMs):
            if let idx = self.probeIndices[nodeName], self.items.indices.contains(idx), self.items[idx].nodeName == nodeName {
                switch outcome {
                case let .succeeded(report):
                    self.items[idx].status = .completed(report: report, elapsedMs: elapsedMs)
                case let .failed(reason, detectedIP, ipv6):
                    self.items[idx].status = .failed(reason: reason, detectedIP: detectedIP, ipv6: ipv6, elapsedMs: elapsedMs)
                }
            }
        }
    }

    private func switchToNode(_ nodeName: String, group: String) {
        guard self.switchingNode == nil, let session = self.batch?.session else { return }
        self.switchingNode = nodeName
        Task {
            defer { self.switchingNode = nil }
            let originalBatch = self.batch
            guard await self.verifyProviderVersions() else {
                if self.batch == originalBatch { self.batch = nil }
                return
            }
            guard self.selectedDestination == group, self.appViewModel.isCurrentControllerSession(session),
                  self.destinations.contains(where: { $0.id == group && $0.eligible.contains(nodeName) }) else { return }
            self.errorMessage = nil
            await self.appViewModel.switchProxy(group: group, target: nodeName)
            if self.appViewModel.isCurrentControllerSession(session), self.proxyStore.groupSelections[group] != nodeName {
                self.errorMessage = self.tr("ui.batch_unlock.switch_unconfirmed", group, nodeName)
            }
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

private struct BatchIPQualityResultRow: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    let item: BatchIPQualityNodeItem
    let sharedIPCount: Int
    let isCurrentSelection: Bool
    let canSwitch: Bool
    let switchBusy: Bool
    let isSwitching: Bool
    let showsDivider: Bool
    let onSwitch: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(alignment: .top, spacing: T.space6) {
            self.leadingIcon
                .frame(width: 16, height: 16)
                .padding(.top, T.space2)

            VStack(alignment: .leading, spacing: T.space4) {
                HStack(spacing: T.space6) {
                    Text(verbatim: self.item.nodeName)
                        .font(.app(size: T.FontSize.callout, weight: self.isCurrentSelection ? .semibold : .medium))
                        .foregroundStyle(self.nativePrimaryLabel)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(self.item.nodeName)
                    if self.isCurrentSelection && !self.canSwitch {
                        SemanticTag(text: self.tr("ui.batch_unlock.current_badge"), tint: self.nativeAccent, monospaced: false)
                    }
                    Spacer(minLength: 0)
                    if let ms = self.item.status.elapsedMs {
                        Text("\(ms) ms")
                            .font(.appMono(size: T.FontSize.caption))
                            .foregroundStyle(self.nativeTertiaryLabel)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    self.trailingStatusOrAction
                }

                switch self.item.status {
                case let .completed(report, _):
                    self.completedDetailView(report)
                case let .failed(reason, detectedIP, ipv6, _):
                    HStack(spacing: T.space4) {
                        SemanticTag(text: self.tr(reason.titleKey), tint: self.failureTint(reason), monospaced: false)
                        if let detectedIP {
                            Text(verbatim: detectedIP)
                                .font(.appMono(size: T.FontSize.caption))
                                .foregroundStyle(self.nativeSecondaryLabel)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if let ipv6 {
                            SemanticTag(text: "IPv6", tint: self.nativeTeal, monospaced: true)
                                .help("IPv6: \(ipv6)")
                        }
                    }
                case .pending, .checking:
                    EmptyView()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, T.space6)
        .padding(.vertical, T.space6)
        .background(
            self.isCurrentSelection
                ? self.nativeAccent.opacity(0.08)
                : self.isHovered ? self.nativeHoverFill.opacity(0.08) : .clear,
            in: RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous))
        .overlay(alignment: .bottom) {
            if self.showsDivider {
                Divider().opacity(0.4).padding(.leading, 26)
            }
        }
        .onHover { self.isHovered = $0 }
        .help(self.rowTooltip)
    }

    @ViewBuilder
    private var trailingStatusOrAction: some View {
        switch self.item.status {
        case .pending:
            SemanticTag(text: self.tr("ui.batch_unlock.status.pending"), tint: self.nativeSecondaryLabel, monospaced: false)
                .fixedSize()
        case .checking:
            SemanticTag(text: self.tr("ui.batch_unlock.status.checking"), tint: self.nativeInfo, monospaced: false)
                .fixedSize()
        case .completed, .failed:
            if self.canSwitch {
                if self.isCurrentSelection {
                    Text(self.tr("ui.batch_unlock.in_use"))
                        .font(.app(size: T.FontSize.caption, weight: .medium))
                        .foregroundStyle(self.nativeAccent)
                        .padding(.horizontal, T.space6)
                        .padding(.vertical, T.space2)
                        .fixedSize()
                } else {
                    Button {
                        self.onSwitch()
                    } label: {
                        Group {
                            if self.isSwitching {
                                ProgressView().controlSize(.mini)
                            } else {
                                Text(self.tr("ui.batch_unlock.use_node"))
                                    .font(.app(size: T.FontSize.caption, weight: .medium))
                            }
                        }
                        .padding(.horizontal, T.space6)
                        .padding(.vertical, T.space2)
                        .foregroundStyle(self.nativeAccent)
                        .background(
                            Capsule(style: .continuous)
                                .fill(self.nativeAccent.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .disabled(self.switchBusy)
                    .fixedSize()
                }
            }
        }
    }

    private func completedDetailView(_ report: NodeIPQualityReport) -> some View {
        VStack(alignment: .leading, spacing: T.space4) {
            HStack(spacing: T.space6) {
                let ipSummary = [report.countryCode, report.primaryIP].compactMap { $0 }.joined(separator: " · ")
                Text(verbatim: ipSummary)
                    .font(.appMono(size: T.FontSize.caption))
                    .foregroundStyle(self.nativeSecondaryLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let asnText = self.asnSummary(report) {
                    Text(verbatim: asnText)
                        .font(.app(size: T.FontSize.caption))
                        .foregroundStyle(self.nativeTertiaryLabel)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: T.space4) {
                    if let score = report.fraudScore {
                        SemanticTag(
                            text: self.tr("ui.batch_ip_quality.score_badge", score, self.tr(report.purityTier.titleKey)),
                            tint: self.tierTint(report.purityTier),
                            monospaced: false)
                    } else {
                        SemanticTag(
                            text: self.tr(report.purityTier.titleKey),
                            tint: self.nativeSecondaryLabel,
                            monospaced: false)
                    }

                    if report.ipType != .unknown {
                        SemanticTag(
                            text: self.tr("ui.egress.type." + report.ipType.rawValue),
                            tint: report.ipType == .residential ? self.nativePositive : self.nativeInfo,
                            monospaced: false)
                    }

                    switch report.ipOrigin {
                    case let .native(country):
                        SemanticTag(
                            text: self.tr("ui.egress.native", country),
                            tint: self.nativePositive,
                            monospaced: false)
                    case let .broadcast(asn, location):
                        let text: String = if let asn, let location {
                            self.tr("ui.egress.broadcast", asn, location)
                        } else if let location {
                            self.tr("ui.egress.broadcast_code", location)
                        } else {
                            self.tr("ui.egress.broadcast_plain")
                        }
                        SemanticTag(text: text, tint: self.nativeWarning, monospaced: false)
                    case .unknown:
                        EmptyView()
                    }

                    if let ipv6 = report.ipv6 {
                        SemanticTag(text: "IPv6", tint: self.nativeTeal, monospaced: true)
                            .help("IPv6: \(ipv6)")
                    }

                    if self.sharedIPCount > 1 {
                        SemanticTag(
                            text: self.tr("ui.batch_ip_quality.shared_ip", self.sharedIPCount),
                            tint: self.nativeWarning,
                            monospaced: false)
                    }

                    if report.alternateEgressIP != nil {
                        SemanticTag(
                            text: self.tr("ui.batch_ip_quality.split_egress"),
                            tint: self.nativeInfo,
                            monospaced: false)
                    }

                    if report.cacheLookup != nil {
                        SemanticTag(text: self.tr("ui.batch_ip_quality.cached_badge", report.source.displayName),
                                    tint: self.nativeSecondaryLabel, monospaced: false)
                    } else if report.source != .ipPure {
                        SemanticTag(
                            text: report.source.displayName,
                            tint: self.nativeSecondaryLabel,
                            monospaced: false)
                    }
                }
            }
        }
    }

    private func asnSummary(_ report: NodeIPQualityReport) -> String? {
        let parts = [report.asnNumber, report.asnOrg].compactMap { $0?.trimmedNonEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private var rowTooltip: String {
        switch self.item.status {
        case let .completed(report, _):
            var lines: [String] = []
            if let ipv4 = report.ipv4 { lines.append("IPv4: \(ipv4)") }
            if let ipv6 = report.ipv6 { lines.append("IPv6: \(ipv6)") }
            if let loc = report.locationSummary { lines.append(loc) }
            if let asn = self.asnSummary(report) { lines.append(asn) }
            if let score = report.fraudScore {
                lines.append(self.tr("ui.batch_ip_quality.tooltip_score", score, self.tr(report.purityTier.titleKey)))
                if let scoreSource = report.actualScoreSource, scoreSource != report.source {
                    lines.append(self.tr("ui.batch_ip_quality.score_source", scoreSource.displayName))
                }
            }
            if !report.riskFlags.isEmpty {
                let flags = report.riskFlags.map { self.tr("ui.egress.flag." + $0.rawValue) }.joined(separator: ", ")
                lines.append(flags)
            }
            if self.sharedIPCount > 1 {
                lines.append(self.tr("ui.batch_ip_quality.shared_ip_hint", self.sharedIPCount))
            }
            if let alternateEgressIP = report.alternateEgressIP {
                lines.append(self.tr("ui.batch_ip_quality.split_egress_hint", report.primaryIP, alternateEgressIP))
            }
            if let cached = report.cacheLookup, let primaryFailure = report.fallbackReason {
                lines.append(self.tr("ui.batch_ip_quality.cached_hint", self.tr(primaryFailure.titleKey),
                                     cached.displayName, report.source.displayName))
                if let secondaryFailure = report.secondaryFailure {
                    lines.append(self.tr("ui.batch_ip_quality.secondary_failure", self.tr(secondaryFailure.titleKey)))
                }
            } else if let cached = report.cacheLookup {
                lines.append(self.tr("ui.batch_ip_quality.cached_split_hint", cached.displayName, report.source.displayName))
                if let secondaryFailure = report.secondaryFailure {
                    lines.append(self.tr("ui.batch_ip_quality.secondary_failure", self.tr(secondaryFailure.titleKey)))
                }
            } else if let fallbackReason = report.fallbackReason {
                lines.append(self.tr("ui.batch_ip_quality.fallback_hint", self.tr(fallbackReason.titleKey), report.source.displayName))
            } else {
                lines.append(self.tr("ui.batch_ip_quality.source_hint", report.source.displayName))
            }
            return lines.joined(separator: "\n")
        case let .failed(reason, detectedIP, ipv6, _):
            var lines = [self.tr(reason.titleKey)]
            if let detectedIP { lines.append("IPv4 (api.ipify.org): \(detectedIP)") }
            if let ipv6 { lines.append("IPv6: \(ipv6)") }
            return lines.joined(separator: "\n")
        case .pending, .checking:
            return self.item.nodeName
        }
    }

    private func tierTint(_ tier: NodeIPPurityTier) -> Color {
        switch tier {
        case .veryClean: self.nativePositive
        case .low: self.nativeTeal
        case .moderate: self.nativeWarning
        case .high: self.nativeCritical
        case .unknown: self.nativeSecondaryLabel
        }
    }

    private func failureTint(_ reason: NodeIPQualityFailure) -> Color {
        switch reason {
        case .rateLimited, .blocked: self.nativeWarning
        case .timeout, .unreachable, .proxyUnavailable, .proxyAuthRequired, .invalidResponse, .routeSelectionMismatch:
            self.nativeCritical
        }
    }

    @ViewBuilder
    private var leadingIcon: some View {
        switch self.item.status {
        case .pending:
            Image(systemName: "circle")
                .font(.app(size: T.FontSize.caption))
                .foregroundStyle(self.nativeTertiaryLabel)
        case .checking:
            ProgressView().controlSize(.mini)
        case let .completed(report, _):
            switch report.purityTier {
            case .veryClean, .low:
                Image(systemName: "checkmark.circle.fill")
                    .font(.app(size: T.FontSize.callout, weight: .semibold))
                    .foregroundStyle(self.tierTint(report.purityTier))
            case .moderate:
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.app(size: T.FontSize.callout, weight: .semibold))
                    .foregroundStyle(self.nativeWarning)
            case .high:
                Image(systemName: "xmark.octagon.fill")
                    .font(.app(size: T.FontSize.callout, weight: .semibold))
                    .foregroundStyle(self.nativeCritical)
            case .unknown:
                Image(systemName: "questionmark.circle")
                    .font(.app(size: T.FontSize.callout, weight: .medium))
                    .foregroundStyle(self.nativeSecondaryLabel)
            }
        case let .failed(reason, _, _, _):
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.app(size: T.FontSize.caption, weight: .semibold))
                .foregroundStyle(self.failureTint(reason))
        }
    }
}
