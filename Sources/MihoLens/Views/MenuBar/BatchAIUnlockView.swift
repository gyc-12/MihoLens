import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

@MainActor
struct BatchProbeRunID {
    private var current = UUID()

    @discardableResult
    mutating func renew() -> UUID {
        current = UUID()
        return current
    }

    func ifCurrent(_ runID: UUID, perform update: () -> Void) {
        guard runID == current else { return }
        update()
    }
}

struct BatchAIUnlockView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @EnvironmentObject var proxyStore: ProxyStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isEnabled) private var isEnabled

    @State private var selectedSource: BatchUnlockSource?
    @Binding var target: BatchAIUnlockTarget
    @Binding var isRunning: Bool
    @State private var skipTimedOut: Bool = true
    @State private var filter: BatchUnlockFilter = .all
    @State private var searchQuery: String = ""

    @State private var items: [BatchUnlockNodeItem] = []
    @State private var probeIndices: [String: Int] = [:]
    @State private var retryBackup: [String: BatchUnlockStatus] = [:]
    @State private var skippedTimedOutCount: Int = 0
    @State private var isStartingCore: Bool = false
    @State private var activeWorkerCount: Int = 0
    @State private var hasRunOnce: Bool = false
    @State private var errorMessage: String?
    @State private var switchingNode: String?
    @State private var selectedDestination: String?
    @State private var probeSession: UUID?
    @State private var probeGeneration: Int?
    @State private var probeProviders: BatchUnlockProviderSnapshot?
    @State private var probeTask: Task<Void, Never>?
    @State private var probeRunID = BatchProbeRunID()

    init(initialSource: BatchUnlockSource?, target: Binding<BatchAIUnlockTarget>, isRunning: Binding<Bool>) {
        self._selectedSource = State(initialValue: initialSource)
        self._target = target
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
        self.probeSession == self.appViewModel.controllerSessionID
            && self.probeGeneration == self.appViewModel.proxyProviderPresentationGeneration
            && !self.appViewModel.isRemoteTarget
            && self.probeProviders?.source == self.resolvedSource
            && self.probeProviders?.matches(self.proxyStore.proxyProvidersDetail) == true
    }

    // The panel polls provider metadata less frequently than it polls group membership.
    private func verifyProviderVersions() async -> Bool {
        guard self.hasCurrentResults, let snapshot = self.probeProviders else { return false }
        guard let client = try? self.appViewModel.clientOrThrow(),
              let summary: ProviderSummary = try? await client.request(.proxyProviders),
              !Task.isCancelled, self.appViewModel.apiClient === client, self.hasCurrentResults,
              self.probeProviders == snapshot else { return false }
        let current = self.appViewModel.visibleRuntimeProviders(summary.providers)
        guard snapshot.matches(current) else {
            self.appViewModel.publishRuntimeProxyProviders(summary.providers)
            return false
        }
        return true
    }

    private var destinations: [BatchUnlockDestination] {
        guard self.hasCurrentResults, self.appViewModel.processManager.isRunning else { return [] }
        return BatchUnlockDestination.choices(groups: self.groups, source: self.resolvedSource,
                                              providers: self.proxyStore.proxyProvidersDetail, items: self.items)
    }

    private var filteredItems: [BatchUnlockNodeItem] {
        let query = self.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = self.items.filter { item in
            guard self.filter.matches(item.status, target: self.target) else { return false }
            guard !query.isEmpty else { return true }
            return item.nodeName.localizedCaseInsensitiveContains(query)
        }
        return BatchUnlockCandidateBuilder.sortedItems(matches)
    }

    private var completedCount: Int {
        self.items.filter { $0.status.isFinished }.count
    }

    private var unlockedCount: Int {
        self.items.filter { $0.status.isUnlocked }.count
    }

    private var googleCNCount: Int {
        self.items.filter { $0.status.isGoogleCN }.count
    }

    private var restrictedCount: Int {
        self.items.filter { BatchUnlockFilter.restricted.matches($0.status, target: self.target) }.count
    }

    private var failedCount: Int {
        self.items.filter { $0.status.isFailureOrIndeterminate }.count
    }

    private var unlockedNodeNames: [String] {
        BatchUnlockCandidateBuilder.unlockedNodeNames(from: self.items)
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

                if self.hasCurrentResults && self.unlockedCount > 0 {
                    Button {
                        self.appViewModel.copyUnlockedNodes(self.unlockedNodeNames, target: self.target)
                    } label: {
                        Label(
                            self.tr(
                                self.target == .googleLocation
                                    ? "ui.batch_unlock.copy_clean"
                                    : "ui.batch_unlock.copy_unlocked",
                                self.unlockedCount),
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
            self.selectedDestination = self.currentGroup?.name
            self.syncPendingItemsFromSelection()
        }
        .onChange(of: self.resolvedSource) { _ in
            self.stopProbe()
            self.selectedDestination = self.currentGroup?.name
            self.hasRunOnce = false
            self.errorMessage = nil
            self.filter = .all
            self.searchQuery = ""
            self.syncPendingItemsFromSelection()
        }
        .onChange(of: self.target) { _ in
            self.stopProbe()
            self.hasRunOnce = false
            self.errorMessage = nil
            self.filter = .all
            self.syncPendingItemsFromSelection()
        }
        .onChange(of: self.skipTimedOut) { _ in
            guard !self.isRunning else { return }
            self.hasRunOnce = false
            self.errorMessage = nil
            self.filter = .all
            self.searchQuery = ""
            self.syncPendingItemsFromSelection()
        }
        .onDisappear {
            self.stopProbe()
            self.probeProviders = nil
        }
    }

    private var canStartProbe: Bool {
        self.appViewModel.canRunBatchAIUnlock
            && self.switchingNode == nil
            && self.resolvedSource != nil
            && !self.currentSelection.nodes.isEmpty
    }

    private var controlsCard: some View {
        VStack(alignment: .leading, spacing: T.space10) {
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

            VStack(alignment: .leading, spacing: T.space4) {
                Text(self.tr("ui.batch_unlock.target_label"))
                    .font(.app(size: T.FontSize.caption, weight: .medium))
                    .foregroundStyle(.secondary)
                Picker("", selection: self.$target) {
                    ForEach(BatchAIUnlockTarget.allCases) { item in
                        Text(self.tr(item.titleKey)).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .disabled(self.isRunning || self.switchingNode != nil)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider().opacity(0.4)

            HStack(spacing: T.space8) {
                Toggle(isOn: self.$skipTimedOut) {
                    Text(self.tr("ui.batch_unlock.skip_timed_out"))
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
                    text: self.tr(unavailableKey),
                    tint: self.nativeWarning,
                    symbol: "exclamationmark.triangle")
            } else {
                SheetNote(
                    text: self.tr(self.target == .geminiAndGoogle ? "ui.batch_unlock.dual_note" : "ui.batch_unlock.isolation_note"),
                    tint: self.nativeInfo,
                    symbol: "lock.shield")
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
                        Button(self.tr("ui.batch_unlock.retry_failed", self.failedCount)) {
                            self.startProbe(retryOnly: true)
                        }
                        .buttonStyle(.link)
                        .controlSize(.small)
                        .disabled(!self.canStartProbe || !self.hasCurrentResults)
                    }
                }
            }

            if self.isRunning || self.hasRunOnce {
                ProgressView(value: Double(self.completedCount), total: Double(max(1, self.items.count)))
                    .progressViewStyle(.linear)
                    .tint(self.unlockedCount > 0 ? self.nativePositive : self.nativeInfo)
            }

            if self.hasRunOnce && !self.hasCurrentResults {
                SheetNote(text: self.tr("ui.batch_unlock.stale"), tint: self.nativeWarning)
            } else if self.unlockedCount > 0 {
                if choices.isEmpty {
                    SheetNote(text: self.tr("ui.batch_unlock.no_destination"))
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

            HStack(spacing: T.space4) {
                self.filterChip(
                    title: self.tr("ui.batch_unlock.filter.all"),
                    count: self.items.count,
                    selected: self.filter == .all) { self.filter = .all }
                self.filterChip(
                    title: self.tr(self.target == .googleLocation
                        ? "ui.batch_unlock.filter.clean"
                        : "ui.batch_unlock.filter.unlocked"),
                    count: self.unlockedCount,
                    selected: self.filter == .unlocked) { self.filter = .unlocked }
                if self.target == .geminiAndGoogle {
                    self.filterChip(
                        title: self.tr("ui.batch_unlock.filter.google_cn"),
                        count: self.googleCNCount,
                        selected: self.filter == .googleCN) { self.filter = .googleCN }
                }
                self.filterChip(
                    title: self.tr(self.target == .googleLocation
                        ? "ui.batch_unlock.filter.google_cn"
                        : "ui.batch_unlock.filter.restricted"),
                    count: self.restrictedCount,
                    selected: self.filter == .restricted) { self.filter = .restricted }
                self.filterChip(
                    title: self.tr("ui.batch_unlock.filter.failed"),
                    count: self.failedCount,
                    selected: self.filter == .failed) { self.filter = .failed }
                Spacer(minLength: 0)
            }

            if self.items.count > 8 {
                self.filterTextField(self.tr("ui.batch_unlock.search_placeholder"), text: self.$searchQuery)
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
                        let googleBadge = self.googleBadge(for: item.status)
                        BatchUnlockResultRow(
                            item: item,
                            isCurrentSelection: item.nodeName == destination?.current,
                            canSwitch: destination?.eligible.contains(item.nodeName) == true,
                            switchBusy: self.switchingNode != nil,
                            isSwitching: self.switchingNode == item.nodeName,
                            showsDivider: index < rows.count - 1,
                            secondaryLabel: googleBadge?.label,
                            secondaryTint: googleBadge?.tint,
                            statusLabel: self.statusBadgeText(for: item.status),
                            statusTint: self.statusTint(for: item.status),
                            currentLabel: self.tr("ui.batch_unlock.current_badge"),
                            useLabel: self.tr("ui.batch_unlock.use_node"),
                            inUseLabel: self.tr("ui.batch_unlock.in_use"))
                        {
                            if let destination { self.switchToNode(item.nodeName, group: destination.id) }
                        }
                    }
                }
            }
        }
        .appSectionCard(padding: T.space12)
    }

    private func syncPendingItemsFromSelection() {
        let selection = self.currentSelection
        self.skippedTimedOutCount = selection.skippedTimedOutCount
        self.items = selection.nodes.enumerated().map { idx, node in
            BatchUnlockNodeItem(nodeName: node, orderIndex: idx, status: .pending)
        }
    }

    private func startProbe(retryOnly: Bool = false) {
        guard let source = self.resolvedSource, !retryOnly || self.hasCurrentResults else { return }
        self.stopProbe()
        self.errorMessage = nil

        let selection = self.currentSelection
        let nodes = retryOnly ? BatchUnlockCandidateBuilder.retryNodes(from: self.items, candidates: selection.nodes) : selection.nodes
        self.skippedTimedOutCount = selection.skippedTimedOutCount
        guard !nodes.isEmpty else {
            if !retryOnly { self.items = [] }
            self.errorMessage = self.emptyNodesMessage
            return
        }

        let context: (probe: BatchAIUnlockProbe, configData: Data, selectedNodes: [String: String])
        do {
            context = try self.appViewModel.makeBatchAIUnlockContext()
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
            self.probeProviders = BatchUnlockProviderSnapshot(source: source, providers: self.proxyStore.proxyProvidersDetail)
            self.items = nodes.enumerated().map { idx, node in
                BatchUnlockNodeItem(nodeName: node, orderIndex: idx, status: .pending)
            }
        }
        self.probeIndices = Dictionary(self.items.enumerated().map { ($0.element.nodeName, $0.offset) },
                                       uniquingKeysWith: { first, _ in first })
        self.probeSession = self.appViewModel.controllerSessionID
        self.probeGeneration = self.appViewModel.proxyProviderPresentationGeneration
        self.isRunning = true
        self.isStartingCore = true
        self.activeWorkerCount = 0
        self.hasRunOnce = true

        let target = self.target
        let providerName = self.resolvedSource?.providerName
        let runID = self.probeRunID.renew()
        self.probeTask = Task {
            do {
                if retryOnly, !(await self.verifyProviderVersions()) {
                    self.probeRunID.ifCurrent(runID) {
                        self.probeProviders = nil
                        self.finishAsCancelled()
                    }
                    return
                }
                try Task.checkCancellation()
                try await context.probe.run(
                    configData: context.configData,
                    nodes: nodes,
                    target: target,
                    selectedNodes: context.selectedNodes,
                    providerName: providerName)
                { event in
                    await MainActor.run {
                        self.probeRunID.ifCurrent(runID) { self.apply(event) }
                    }
                }
                await MainActor.run {
                    self.probeRunID.ifCurrent(runID) {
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

    private func apply(_ event: BatchAIUnlockEvent) {
        switch event {
        case .startingCore:
            self.isStartingCore = true
        case let .running(workerCount):
            self.isStartingCore = false
            self.activeWorkerCount = workerCount
        case let .nodeChecking(nodeName):
            if let idx = probeIndices[nodeName], items.indices.contains(idx), items[idx].nodeName == nodeName {
                self.items[idx].status = .checking
            }
        case let .nodeCompleted(nodeName, result, googleLocation, elapsedMs):
            if let idx = probeIndices[nodeName], items.indices.contains(idx), items[idx].nodeName == nodeName {
                self.items[idx].status = .completed(
                    result: result,
                    googleLocation: googleLocation,
                    elapsedMs: elapsedMs)
            }
        }
    }

    private func switchToNode(_ nodeName: String, group: String) {
        guard self.switchingNode == nil, let session = self.probeSession else { return }
        self.switchingNode = nodeName
        Task {
            defer { self.switchingNode = nil }
            guard await self.verifyProviderVersions() else {
                self.probeProviders = nil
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

    private func googleBadge(for status: BatchUnlockStatus) -> (label: String, tint: Color)? {
        guard case let .completed(_, googleLocation?, _) = status else { return nil }
        switch googleLocation {
        case let .regionSupported(code):
            return (self.tr("ui.batch_unlock.google_clean_short", code), self.nativePositive)
        case .regionRestricted("CN"):
            return (self.tr("ui.batch_unlock.google_cn_short"), self.nativeCritical)
        case let .regionRestricted(code):
            let label = code.map { self.tr("ui.sites.restricted_region", $0) } ?? self.tr("ui.sites.restricted")
            return (label, self.nativeWarning)
        case .indeterminate:
            return (self.tr("ui.batch_unlock.google_unknown_short"), self.nativeSecondaryLabel)
        case let .unconfirmed(issue):
            return ("Google · " + issue.title(language: self.language), self.nativeWarning)
        case .timeout:
            return ("Google · " + self.tr("ui.common.timeout"), self.nativeCritical)
        case .unreachable, .proxyUnavailable, .proxyAuthRequired, .controllerError:
            return (self.tr("ui.batch_unlock.google_error_short"), self.nativeCritical)
        case let .reachable(ms):
            return (self.tr("ui.common.latency_ms", ms), self.nativePositive)
        }
    }

    private func statusBadgeText(for status: BatchUnlockStatus) -> String {
        switch status {
        case .pending:
            return self.tr("ui.batch_unlock.status.pending")
        case .checking:
            return self.tr("ui.batch_unlock.status.checking")
        case let .completed(result, googleLocation, _):
            let prefix = googleLocation == nil ? "" : "Gemini · "
            switch result {
            case let .unconfirmed(issue): return prefix + issue.title(language: self.language)
            case let .regionSupported(code):
                if googleLocation != nil { return self.tr("ui.batch_unlock.gemini_supported_short", code) }
                if self.target == .googleLocation { return self.tr("ui.batch_unlock.google_clean", code) }
                return self.tr("ui.sites.supported", code)
            case let .regionRestricted(code):
                if googleLocation != nil {
                    return code.map { self.tr("ui.batch_unlock.gemini_restricted_short", $0) }
                        ?? self.tr("ui.batch_unlock.gemini_restricted_plain")
                }
                if self.target == .googleLocation && code == "CN" { return self.tr("ui.batch_unlock.google_cn") }
                if let code {
                    return self.tr("ui.sites.restricted_region", code)
                } else {
                    return self.tr("ui.sites.restricted")
                }
            case .indeterminate:
                return self.tr(googleLocation == nil ? "ui.sites.indeterminate" : "ui.batch_unlock.gemini_unknown_short")
            case .timeout:
                return prefix + self.tr("ui.common.timeout")
            case .unreachable:
                return prefix + self.tr("ui.sites.unreachable")
            case .proxyUnavailable:
                return prefix + self.tr("ui.sites.proxy_unavailable")
            case .proxyAuthRequired:
                return prefix + self.tr("ui.sites.proxy_auth_required")
            case .controllerError:
                return prefix + self.tr("ui.sites.controller_error")
            case let .reachable(ms):
                return self.tr("ui.common.latency_ms", ms)
            }
        }
    }

    private func statusTint(for status: BatchUnlockStatus) -> Color {
        switch status {
        case .pending:
            self.nativeSecondaryLabel
        case .checking:
            self.nativeInfo
        case let .completed(result, _, _):
            switch result {
            case .regionSupported, .reachable:
                self.nativePositive
            case .regionRestricted("CN") where self.target == .googleLocation:
                self.nativeCritical
            case .regionRestricted:
                self.nativeWarning
            case .indeterminate, .unconfirmed:
                self.nativeSecondaryLabel
            case .timeout, .unreachable, .proxyUnavailable, .proxyAuthRequired, .controllerError:
                self.nativeCritical
            }
        }
    }

    private func errorText(for error: BatchAIUnlockError) -> String {
        switch error {
        case .remoteTargetUnsupported:
            self.tr("ui.batch_unlock.error.remote_unsupported")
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

private struct BatchUnlockResultRow: View {
    let item: BatchUnlockNodeItem
    let isCurrentSelection: Bool
    let canSwitch: Bool
    let switchBusy: Bool
    let isSwitching: Bool
    let showsDivider: Bool
    let secondaryLabel: String?
    let secondaryTint: Color?
    let statusLabel: String
    let statusTint: Color
    let currentLabel: String
    let useLabel: String
    let inUseLabel: String
    let onSwitch: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: T.space6) {
            self.leadingIcon
                .frame(width: 16, height: 16)

            VStack(alignment: .leading, spacing: T.space4) {
                HStack(spacing: T.space4) {
                    Text(verbatim: self.item.nodeName)
                        .font(.app(size: T.FontSize.callout, weight: self.isCurrentSelection ? .semibold : .medium))
                        .foregroundStyle(nativePrimaryLabel)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(self.item.nodeName)
                    if self.isCurrentSelection && !self.canSwitch {
                        SemanticTag(text: self.currentLabel, tint: nativeAccent, monospaced: false)
                    }
                }
                if let secondaryLabel = self.secondaryLabel, let secondaryTint = self.secondaryTint {
                    let primary = SemanticTag(text: self.statusLabel, tint: self.statusTint, monospaced: false)
                    let secondary = SemanticTag(text: secondaryLabel, tint: secondaryTint, monospaced: false)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: T.space4) {
                            primary
                            secondary
                        }
                        .fixedSize()
                        VStack(alignment: .leading, spacing: T.space4) {
                            primary
                            secondary
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let ms = self.item.status.elapsedMs {
                Text("\(ms) ms")
                    .font(.appMono(size: T.FontSize.caption))
                    .foregroundStyle(nativeTertiaryLabel)
                    .lineLimit(1)
                    .fixedSize()
            }

            if self.secondaryLabel == nil {
                SemanticTag(text: self.statusLabel, tint: self.statusTint, monospaced: false)
                    .fixedSize()
            }

            if self.canSwitch {
                if self.isCurrentSelection {
                    Text(self.inUseLabel)
                        .font(.app(size: T.FontSize.caption, weight: .medium))
                        .foregroundStyle(nativeAccent)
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
                                Text(self.useLabel)
                                    .font(.app(size: T.FontSize.caption, weight: .medium))
                            }
                        }
                        .padding(.horizontal, T.space6)
                        .padding(.vertical, T.space2)
                        .foregroundStyle(nativeAccent)
                        .background(
                            Capsule(style: .continuous)
                                .fill(nativeAccent.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .disabled(self.switchBusy)
                    .fixedSize()
                }
            }
        }
        .padding(.horizontal, T.space6)
        .padding(.vertical, T.space6)
        .background(
            self.isCurrentSelection
                ? nativeAccent.opacity(0.08)
                : self.isHovered ? nativeHoverFill.opacity(0.08) : .clear,
            in: RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous))
        .overlay(alignment: .bottom) {
            if self.showsDivider {
                Divider().opacity(0.4).padding(.leading, 26)
            }
        }
        .onHover { self.isHovered = $0 }
    }

    @ViewBuilder
    private var leadingIcon: some View {
        switch self.item.status {
        case .pending:
            Image(systemName: "circle")
                .font(.app(size: T.FontSize.caption))
                .foregroundStyle(nativeTertiaryLabel)
        case .checking:
            ProgressView().controlSize(.mini)
        case let .completed(result, googleLocation, _):
            if googleLocation == .regionRestricted("CN") || result == .regionRestricted("CN") {
                Image(systemName: "xmark.octagon.fill")
                    .font(.app(size: T.FontSize.callout, weight: .semibold))
                    .foregroundStyle(nativeCritical)
            } else if self.item.status.isFailureOrIndeterminate, case .regionSupported = result {
                Image(systemName: "questionmark.circle")
                    .foregroundStyle(nativeWarning)
            } else {
                switch result {
                case .regionSupported, .reachable:
                    Image(systemName: "checkmark.circle.fill")
                        .font(.app(size: T.FontSize.callout, weight: .semibold))
                        .foregroundStyle(nativePositive)
                case .regionRestricted:
                    Image(systemName: "xmark.octagon.fill")
                        .font(.app(size: T.FontSize.callout, weight: .semibold))
                        .foregroundStyle(nativeWarning)
                case .indeterminate, .unconfirmed:
                    Image(systemName: "questionmark.circle")
                        .font(.app(size: T.FontSize.callout, weight: .medium))
                        .foregroundStyle(nativeSecondaryLabel)
                case .timeout, .unreachable, .proxyUnavailable, .proxyAuthRequired, .controllerError:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.app(size: T.FontSize.caption, weight: .semibold))
                        .foregroundStyle(nativeCritical)
                }
            }
        }
    }
}
