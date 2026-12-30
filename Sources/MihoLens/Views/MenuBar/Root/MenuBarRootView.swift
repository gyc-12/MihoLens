import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

enum RootTab: String, CaseIterable, Hashable {
    case proxy
    case rules
    case connections
    case logs
    case system

    var titleKey: String {
        switch self {
        case .proxy: "ui.tab.proxy"
        case .rules: "ui.tab.rules"
        case .connections: "ui.tab.connections"
        case .logs: "ui.tab.logs"
        case .system: "ui.tab.system"
        }
    }

    var symbolName: String {
        switch self {
        case .proxy: "square.grid.2x2.fill"
        case .rules: "arrow.left.arrow.right"
        case .connections: "link"
        case .logs: "doc.fill"
        case .system: "gearshape.fill"
        }
    }
}

enum LogLevelFilter: Hashable, CaseIterable {
    case info
    case warning
    case error

    var titleKey: String {
        switch self {
        case .info: "ui.log_filter.info"
        case .warning: "ui.log_filter.warning"
        case .error: "ui.log_filter.error"
        }
    }
}

struct MenuBarRootView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @EnvironmentObject var proxyStore: ProxyStore
    @EnvironmentObject var remoteMachineStore: RemoteMachineStore
    @EnvironmentObject var popoverLayoutModel: PopoverLayoutModel
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    @StateObject var rootViewModel: ProxyGroupsViewModel
    @State private var settingsScope: SettingsScope = .core
    @State private var tabScrollOffsets = Dictionary(uniqueKeysWithValues: RootTab.allCases.map { ($0, PanelScrollOffset()) })

    init(rootViewModel: @autoclosure @escaping () -> ProxyGroupsViewModel = ProxyGroupsViewModel()) {
        self._rootViewModel = StateObject(wrappedValue: rootViewModel())
    }
    @Namespace var segmentedSelectionNamespace

    @State var switchingMode: CoreMode?
    @State var isSwitchingMachine = false
    @State var showRemoteMachineManager = false
    @State var hoveredMode: CoreMode?
    @State var hoveredTab: RootTab?
    @State var topHeaderHeight: CGFloat = 0
    @State var modeAndTabSectionHeight: CGFloat = 0
    @State var footerBarHeight: CGFloat = 0
    @State var currentTabContentHeight: CGFloat = 0
    @AppStorage("miholens.proxy.group.hide_hidden") var hideHiddenProxyGroups: Bool = true

    var contentWidth: CGFloat {
        T.contentWidth
    }

    func setCurrentTabWithoutAnimation(_ tab: RootTab) {
        guard self.rootViewModel.currentTab != tab else { return }

        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            self.rootViewModel.syncCurrentTab(tab)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            self.panelContent
            Spacer(minLength: 0)
        }
        .frame(width: T.panelWidth, alignment: .topLeading)
        .sheet(item: self.$appViewModel.quickRuleEditorContext) { context in
            QuickRuleEditorView(context: context)
                .environmentObject(self.appViewModel)
        }
        .sheet(item: self.$appViewModel.proxyProviderEditorContext) { context in
            ProxyProviderEditorView(context: context).environmentObject(self.appViewModel)
        }
        .sheet(item: self.$appViewModel.groupEditorContext) { context in
            NativeGroupEditorView(context: context)
                .environmentObject(self.appViewModel)
                .environmentObject(self.proxyStore)
        }
        .sheet(item: self.$appViewModel.proxyGroupOrderEditorContext) { context in
            ProxyGroupOrderEditorView(context: context).environmentObject(self.appViewModel)
        }
        .sheet(item: self.$appViewModel.proxyGroupNodeEditContext) { context in
            ProxyGroupNodeEligibilityView(context: context).environmentObject(self.appViewModel)
        }
        .sheet(item: self.$appViewModel.networkCheckContext) { context in
            NetworkCheckSheet(context: context)
                .environmentObject(self.appViewModel)
                .environmentObject(self.proxyStore)
        }
        .sheet(isPresented: self.$appViewModel.showsTrafficStatistics) {
            TrafficStatisticsView().environmentObject(self.appViewModel)
        }
        .sheet(item: self.$appViewModel.ruleLibraryContext) { context in
            RuleLibraryView(context: context).environmentObject(self.appViewModel)
        }
        .sheet(item: self.$appViewModel.domainRouteContext, onDismiss: {
            self.appViewModel.completeDomainRouteFollowUp()
        }) { context in
            DomainRouteTestView(context: context).environmentObject(self.appViewModel)
        }
        .sheet(item: self.$appViewModel.nativeRuleEditorContext) { context in
            NativeRuleEditorView(context: context).environmentObject(self.appViewModel)
        }
        .sheet(item: self.$appViewModel.applicationRuleEditorContext) { context in
            ApplicationRuleEditorView(context: context).environmentObject(self.appViewModel)
        }
        .sheet(item: self.$appViewModel.connectionDetailContext, onDismiss: {
            self.appViewModel.completeConnectionRuleNavigation()
        }) { connection in
            ConnectionDetailView(snapshot: connection.connection, closedAt: connection.closedAt)
                .environmentObject(self.appViewModel)
                .environmentObject(self.appViewModel.connectionsStore)
                .environmentObject(self.proxyStore)
        }
        .sheet(isPresented: Binding(
            get: { self.appViewModel.proxyGroupDetailName != nil },
            set: { if !$0 { self.appViewModel.proxyGroupDetailName = nil } })) {
                if let name = self.appViewModel.proxyGroupDetailName {
                    ProxyGroupDetailView(name: name)
                        .environmentObject(self.appViewModel).environmentObject(self.proxyStore)
                }
            }
    }

    private var panelSections: some View {
        VStack(spacing: 0) {
            MenuBarHeaderView(
                showRemoteMachineManager: self.$showRemoteMachineManager,
                isSwitchingMachine: self.$isSwitchingMachine)
                .frame(maxWidth: .infinity, alignment: .leading)
                .reportHeight { updateSectionHeight($0, target: .header) }

            modeAndTabSection
                .frame(maxWidth: .infinity, alignment: .leading)
                .reportHeight { updateSectionHeight($0, target: .modeAndTab) }

            ScrollView(.vertical) {
                self.measuredTabContent(for: self.rootViewModel.currentTab)
                    .background { PanelScrollIndicatorGuard() }
                    .background {
                        if let position = self.tabScrollOffsets[self.rootViewModel.currentTab] {
                            PanelScrollCheckpoint(position: position)
                        }
                    }
            }
            .id(self.rootViewModel.currentTab)
            .scrollIndicators(.hidden)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: tabScrollAreaHeight, alignment: .top)

            footerBar
                .frame(maxWidth: .infinity, alignment: .leading)
                .reportHeight { updateSectionHeight($0, target: .footer) }
        }
    }

    private var styledPanelContent: some View {
        self.panelSections
            .frame(width: self.contentWidth, alignment: .topLeading)
            .padding(.horizontal, T.panelInset)
            .frame(
                width: T.panelWidth,
                height: resolvedPanelHeight,
                alignment: .topLeading)
            .background(self.panelBackground)
            .clipShape(
                RoundedRectangle(
                    cornerRadius: T.panelCornerRadius, style: .continuous))
    }

    private struct ProxyGroupSectionInput: Equatable {
        let groups: [ProxyGroup]
        let hideHiddenGroups: Bool
        let currentMode: CoreMode
        let orderScope: ProxyGroupOrderScope?
        let orderRevision: Int
    }

    private var proxyGroupSectionInput: ProxyGroupSectionInput {
        ProxyGroupSectionInput(
            groups: self.proxyStore.proxyGroups,
            hideHiddenGroups: self.hideHiddenProxyGroups,
            currentMode: self.appViewModel.currentMode,
            orderScope: self.appViewModel.proxyGroupOrderScope,
            orderRevision: self.appViewModel.proxyGroupOrderRevision)
    }

    private func syncProxyGroupSections(_ input: ProxyGroupSectionInput) {
        self.rootViewModel.updateFilteredProxyGroups(
            from: input.groups,
            hideHiddenGroups: input.hideHiddenGroups,
            currentMode: input.currentMode,
            displayOrder: self.appViewModel.preferredProxyGroupNames)
    }

    var panelContent: some View {
        self.styledPanelContent
            .onAppear {
                self.setCurrentTabWithoutAnimation(self.appViewModel.activeMenuTab)
                self.appViewModel.setActiveMenuTab(self.rootViewModel.currentTab)
                self.syncProxyGroupSections(self.proxyGroupSectionInput)
                publishPreferredPanelHeight()
            }
            .onChange(of: self.rootViewModel.currentTab) { tab in
                self.currentTabContentHeight = 0
                self.appViewModel.setActiveMenuTab(tab)
            }
            .onChange(of: self.appViewModel.activeMenuTab) { tab in
                guard self.rootViewModel.currentTab != tab else { return }
                self.setCurrentTabWithoutAnimation(tab)
                self.currentTabContentHeight = 0
            }
            .onChange(of: resolvedPanelHeight) { _ in
                publishPreferredPanelHeight()
            }
            .onChange(of: self.popoverLayoutModel.maxPanelHeight) { _ in
                publishPreferredPanelHeight()
            }
            // Pass the new snapshot directly so legacy onChange never reads a stale @AppStorage capture on self.
            .onChange(of: self.proxyGroupSectionInput) { input in
                self.syncProxyGroupSections(input)
            }
    }

    @ViewBuilder
    func tabBody(for tab: RootTab) -> some View {
        switch tab {
        case .proxy:
            ProxyTabView(rootViewModel: self.rootViewModel)
        case .rules:
            RulesTabView()
        case .connections:
            ConnectionsTabView()
        case .logs:
            LogsTabView().id(self.appViewModel.controllerSessionID)
        case .system:
            SystemTabView(scope: self.$settingsScope)
        }
    }

    func tabUsesDynamicHeight(_ tab: RootTab) -> Bool {
        switch tab {
        case .proxy, .system:
            true
        case .rules, .connections, .logs:
            false
        }
    }

    @ViewBuilder
    func measuredTabContent(for tab: RootTab) -> some View {
        let content = self.tabContent(for: tab)
            .frame(maxWidth: .infinity, alignment: .leading)

        if self.tabUsesDynamicHeight(tab) {
            content.reportHeight { updateCurrentTabContentHeight($0, for: tab) }
        } else {
            content
        }
    }

    @ViewBuilder
    func tabContent(for tab: RootTab) -> some View {
        let content = self.tabBody(for: tab)
            .padding(.top, T.space10)
            .padding(.bottom, T.space10)

        if self.tabUsesDynamicHeight(tab) {
            content.fixedSize(horizontal: false, vertical: true)
        } else {
            content
        }
    }

    var panelBackground: some View {
        AppMaterialSurface(
            cornerRadius: T.panelCornerRadius,
            fallbackStyle: .material(.regularMaterial),
            stroke: nativeSeparator)
            .shadow(
                color: self.nativeShadow.opacity(
                    T.Shadow.standard.opacity),
                radius: T.Shadow.standard.radius,
                x: T.Shadow.standard.x,
                y: T.Shadow.standard.y)
    }

}
