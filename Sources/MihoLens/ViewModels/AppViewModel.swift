import AppKit
import Foundation
import SwiftUI

@MainActor
final class AppViewModel: ObservableObject {
    @Published var lifecycle = CoreLifecycleCoordinator() {
        didSet { self.refreshMenuBarDisplaySnapshotIfNeeded() }
    }

    @Published var version: String = "-"
    @Published var controller: String = "127.0.0.1:9090"
    @Published var externalControllerDisplay: String = "127.0.0.1:9090"
    var localExternalControllerDisplay: String = "127.0.0.1:9090"
    @Published var controllerUIURL: String =
        "https://metacubex.github.io/metacubexd/#/setup?http=true&hostname=127.0.0.1&port=9090&secret="
    @Published var controllerSecret: String?
    var hasConfiguredExternalUI = false
    var configuredExternalUIName: String?

    let trafficStore = TrafficStore()
    let trafficStatisticsCollector: TrafficStatisticsCollector
    let acquisition = DataAcquisitionCoordinator()
    @Published var trafficStatisticsEnabled: Bool {
        didSet {
            guard self.trafficStatisticsEnabled != oldValue else { return }
            self.defaults.set(self.trafficStatisticsEnabled, forKey: Self.trafficStatisticsEnabledKey)
            if !self.trafficStatisticsEnabled {
                self.acquisition.invalidateFrames(collector: self.trafficStatisticsCollector)
                self.trafficStatisticsCollector.pause(targetID: currentTrafficStatsTargetID)
            }
            self.updateDataAcquisitionPolicy()
        }
    }
    @Published var showsTrafficStatistics = false
    @Published var isConfiguringConnectionTarget = false
    var runtimeFindProcessMode: String?

    var currentTrafficStatsTargetID: String {
        switch self.remoteMachineStore.activeTarget {
        case .local: "local"
        case let .remote(machine): "remote:\(machine.id.uuidString)"
        }
    }

    var traffic: TrafficSnapshot {
        get { self.trafficStore.traffic }
        set { self.trafficStore.traffic = newValue }
    }

    var memory: MemorySnapshot {
        get { self.trafficStore.memory }
        set { self.trafficStore.memory = newValue }
    }

    var displayUpTotal: Int64 {
        get { self.trafficStore.displayUpTotal }
        set { self.trafficStore.displayUpTotal = newValue }
    }

    var displayDownTotal: Int64 {
        get { self.trafficStore.displayDownTotal }
        set { self.trafficStore.displayDownTotal = newValue }
    }

    var trafficHistoryUp: [Int64] {
        get { self.trafficStore.trafficHistoryUp }
        set { self.trafficStore.trafficHistoryUp = newValue }
    }

    var trafficHistoryDown: [Int64] {
        get { self.trafficStore.trafficHistoryDown }
        set { self.trafficStore.trafficHistoryDown = newValue }
    }

    let connectionsStore = ConnectionsStore()
    static let quitBehaviorKey = "miholens.app.quit_behavior"
    @Published var quitBehavior: QuitBehavior {
        didSet { self.defaults.set(self.quitBehavior.rawValue, forKey: Self.quitBehaviorKey) }
    }
    var isAskingToQuit = false
    var isRestartingApp = false
    var didLeaveCoreRunning = false
    var backgroundCoreNeedsRestart = false
    private static let autoCloseConnectionsKey = "miholens.proxy.auto_close_connections_on_switch"
    @Published var autoCloseConnectionsOnSwitch: Bool {
        didSet { self.defaults.set(self.autoCloseConnectionsOnSwitch, forKey: Self.autoCloseConnectionsKey) }
    }

    @Published var currentMode: CoreMode = .rule
    @Published var logLevel: String = "info"
    @Published var port: Int?
    @Published var socksPort: Int?
    @Published var redirPort: Int?
    @Published var tproxyPort: Int?
    @Published var mixedPort: Int = 7890

    @Published var mihomoBinaryPath: String = "-"
    @Published var selectedConfigName: String = "-"
    var presentedConfigURL: URL?
    @Published var configDirectoryPath: String = "-"
    @Published var availableConfigFileNames: [String] = []
    @Published var remoteConfigMenuStates: [String: RemoteConfigMenuState] = [:]
    @Published var quickRuleEditorContext: QuickRuleEditorContext?
    @Published var applicationRuleEditorContext: ApplicationRuleEditorContext?
    @Published var isOpeningApplicationRules = false
    let nativeSnapshotCache = NativeConfigSnapshotCache()
    var nativeSnapshotTask: Task<Void, Never>?
    var presentedSnapshotID: UUID?
    var presentedSnapshotURL: URL?
    @Published var nativeProxyProviderDocument: NativeProxyProviderDocument?
    @Published var nativeProxyProviderError: String?
    @Published var nativeProxyProviderNotice: String?
    @Published var nativeSnifferSnapshot: NativeSnifferSnapshot?
    @Published var nativeDNSSnapshot: NativeDNSSnapshot?
    @Published var isNativeDNSSaving = false
    @Published var proxyProviderEditorContext: ProxyProviderEditorContext?
    @Published var groupEditorContext: GroupEditorContext?
    @Published var proxyGroupOrderEditorContext: ProxyGroupOrderEditorContext?
    @Published var proxyGroupOrderRevision = 0
    @Published var proxyGroupNodeEditContext: ProxyGroupNodeEditContext?
    @Published var proxyGroupNodeVisibilityRevision = 0
    @Published var networkCheckContext: NetworkCheckContext?
    @Published var customHealthcheckURL: String = ""
    @Published var appliedProviderConfig: AppliedProviderConfig?
    var ipQualityHistory = BatchIPQualityHistory()
    var proxyProviderPresentationGeneration = 0 {
        didSet { self.ipQualityHistory = BatchIPQualityHistory() }
    }
    var pendingSelections: [String: UUID] = [:]
    var isProxyProviderSaving = false
    @Published var nativeRuleDocument: NativeRuleDocument? {
        didSet {
            guard self.nativeRuleDocument != oldValue else { return }
            self.nativeRuleDocumentRevision &+= 1
            self.nativeRulesPresentationCache = nil
            self.nativeHealthcheckCache = nil
        }
    }
    private(set) var nativeRuleDocumentRevision: UInt64 = 0
    var nativeRulesPresentationCache: NativeRulesPresentationCache?
    var nativeHealthcheckCache: NativeHealthcheckCache?

    @discardableResult
    func releaseTransientUICaches() -> Task<Void, Never> {
        FileIconThumbnailCache.clear()
        ConnectionsTabView.clearTextWidthCache()
        self.nativeRulesPresentationCache = nil
        self.nativeHealthcheckCache = nil
        return Task { [proxyGroupIconCache] in await proxyGroupIconCache.clearMemoryCache() }
    }

    @Published var nativeRuleDocumentError: String?
    @Published var nativeRuleEditorContext: NativeRuleEditorContext?
    @Published var ruleLibraryContext: RuleLibraryContext?
    @Published var domainRouteContext: DomainRouteContext?
    var pendingDomainRouteQuickTarget: QuickRuleTarget?
    @Published var nativeRuleSavingIndex: Int?
    @Published var nativeRuleSaveNotice: String?
    var lastRuleSaveApplied = false
    var isQuickRuleSaving: Bool { lifecycle.writer != nil }
    var canBeginNativeWrite: Bool {
        !isRemoteTarget && canChangeMachineTarget && !modeSwitchInFlight && providerUpdating.isEmpty
    }
    @Published var isReadingBrowser = false
    var browserSourceBundleID: String?

    @Published var isPinned: Bool = false

    func togglePinned() {
        self.isPinned.toggle()
    }

    let proxyStore = ProxyStore()
    var proxyGroups: [ProxyGroup] {
        get { self.proxyStore.proxyGroups }
        set { self.proxyStore.proxyGroups = newValue }
    }

    var groupLatencyLoading: Set<String> {
        get { self.proxyStore.groupLatencyLoading }
        set { self.proxyStore.groupLatencyLoading = newValue }
    }

    var proxyLatencyTesting: Set<ProxyLatencyTestKey> {
        get { self.proxyStore.proxyLatencyTesting }
        set { self.proxyStore.proxyLatencyTesting = newValue }
    }

    var proxyDelaySamples: [String: [Int]] {
        self.proxyStore.proxyDelaySamples
    }

    var proxyLatencyHistory: [String: [ProxyLatencySample]] {
        get { self.proxyStore.proxyLatencyHistory }
        set { self.proxyStore.proxyLatencyHistory = newValue }
    }

    var proxyNodeTypes: [String: String] {
        get { self.proxyStore.proxyNodeTypes }
        set { self.proxyStore.proxyNodeTypes = newValue }
    }

    var providerProxyCount: Int {
        get { self.proxyStore.providerProxyCount }
        set { self.proxyStore.providerProxyCount = newValue }
    }

    var providerRuleCount: Int {
        get { self.proxyStore.providerRuleCount }
        set { self.proxyStore.providerRuleCount = newValue }
    }

    var rulesCount: Int {
        get { self.proxyStore.rulesCount }
        set { self.proxyStore.rulesCount = newValue }
    }

    var proxyProvidersDetail: [String: ProviderDetail] {
        get { self.proxyStore.proxyProvidersDetail }
        set { self.proxyStore.proxyProvidersDetail = newValue }
    }

    var sortedProxyProviderNames: [String] {
        self.proxyStore.sortedProxyProviderNames
    }

    var providerUpdating: Set<String> {
        get { self.proxyStore.providerUpdating }
        set { self.proxyStore.providerUpdating = newValue }
    }

    var ruleProviders: [String: ProviderDetail] {
        get { self.proxyStore.ruleProviders }
        set { self.proxyStore.ruleProviders = newValue }
    }

    var ruleItems: [RuleItem] {
        get { self.proxyStore.ruleItems }
        set { self.proxyStore.ruleItems = newValue }
    }

    var isRuleProvidersRefreshing: Bool {
        get { self.proxyStore.isRuleProvidersRefreshing }
        set { self.proxyStore.isRuleProvidersRefreshing = newValue }
    }

    @Published var isSystemProxyEnabled: Bool = false
    @Published var systemProxyEnableIntentInFlight: Bool = false
    @Published var systemProxyHelperFailureReason: SystemProxyHelperFailureReason?
    @Published var systemProxyHelperFailureMessage: String?
    @Published var systemProxyHelperInstalled: Bool?
    @Published var systemProxyHelperProcessRunning: Bool?
    @Published var systemProxyActiveDisplay: String?
    @Published var systemProxyOpenFailureHint: String?
    @Published var systemProxyExceptions: [EditableSystemProxyException] = []
    @Published var systemProxyNewException: String = ""
    @Published var ssidStrategyRules: [SSIDStrategyRule] = []
    @Published var ssidStrategyCurrentSSID: String?
    @Published var ssidStrategyAuthorizationStatus: SSIDMonitorAuthorizationStatus = .notDetermined
    @Published var statusItemBanner: StatusItemBanner?

    var isProxySyncing: Bool {
        get { self.proxyStore.isProxySyncing }
        set { self.proxyStore.isProxySyncing = newValue }
    }

    @Published var isTunEnabled: Bool = false {
        didSet { self.refreshMenuBarDisplaySnapshotIfNeeded() }
    }

    @Published var isTunSyncing: Bool = false

    @Published var tunStack: String?

    @Published var apiStatus: APIHealth = .unknown {
        didSet { self.refreshMenuBarDisplaySnapshotIfNeeded() }
    }

    let logsStore = LogsStore()
    var errorLogs: [AppErrorLogEntry] {
        get { self.logsStore.errorLogs }
        set { self.logsStore.errorLogs = newValue }
    }

    var startupErrorMessage: String? {
        get { self.logsStore.startupErrorMessage }
        set { self.logsStore.startupErrorMessage = newValue }
    }

    var coreActionState: CoreActionState {
        get { lifecycle.action }
        set { lifecycle.action = newValue }
    }
    @Published var coreUpgradeState: CoreUpgradeState = .idle
    @Published var geoUpdateState: GeoUpdateState = .idle
    var providerRefreshStatus: ProviderRefreshStatus {
        get { self.proxyStore.providerRefreshStatus }
        set { self.proxyStore.providerRefreshStatus = newValue }
    }

    @Published var uiLanguage: AppLanguage = .zhHans
    @Published var appearanceMode: AppAppearanceMode = .system
    @Published var appIconVariant: AppIconVariant = .obsidian
    var currentAppIconImage: NSImage? {
        BrandIcon.image(for: self.appIconVariant) ?? BrandIcon.image
    }
    @Published var isPanelPresented: Bool = false
    @Published var activeMenuTab: RootTab = .proxy
    @Published var searchFocusRequestID: Int = 0
    @Published var connectionDetailContext: ConnectionListRow?
    @Published var proxyGroupDetailName: String?

    var hasPresentedSheetContext: Bool {
        // An app-modal quit alert has no sheet parent; leave Esc and outside clicks to AppKit.
        self.isAskingToQuit
            || self.quickRuleEditorContext != nil
            || self.applicationRuleEditorContext != nil
            || self.proxyProviderEditorContext != nil
            || self.groupEditorContext != nil
            || self.proxyGroupOrderEditorContext != nil
            || self.proxyGroupNodeEditContext != nil
            || self.nativeRuleEditorContext != nil
            || self.ruleLibraryContext != nil
            || self.domainRouteContext != nil
            || self.connectionDetailContext != nil
            || self.proxyGroupDetailName != nil
            || self.networkCheckContext != nil
            || self.showsTrafficStatistics
    }

    func requestSearchFocus() {
        self.searchFocusRequestID &+= 1
    }
    @Published var ruleNavigationIDs: Set<String> = []
    var pendingConnectionRuleNavigation = false
    @Published var launchAtLoginEnabled: Bool = false
    @Published var launchAtLoginErrorMessage: String?
    @Published var latestAppReleaseInfo: AppReleaseInfo?
    @Published private(set) var menuBarDisplaySnapshot = MenuBarDisplay(
        mode: .iconOnly,
        symbolName: "bolt.slash.circle",
        speedLines: nil,
        isRunning: false,
        isTunEnabled: false)

    @Published var settingsAllowLan: Bool = false
    @Published var settingsIPv6: Bool = false
    @Published var settingsTCPConcurrent: Bool = false
    @Published var settingsLogLevel: String = ConfigLogLevel.info.rawValue
    @Published var settingsPort: String = "0"
    @Published var settingsSocksPort: String = "0"
    @Published var settingsMixedPort: String = "7890"
    @Published var settingsRedirPort: String = "0"
    @Published var settingsTProxyPort: String = "0"

    @Published var settingsSyncingKey: String?
    var isCoreSettingSyncing: Bool {
        self.settingsSyncingKey != nil
    }

    enum SettingsFailure: Equatable {
        case message(String)
        case lastProxyPort
    }

    @Published var settingsFailure: SettingsFailure?
    var settingsErrorMessage: String? {
        get {
            switch settingsFailure {
            case let .message(text): text
            case .lastProxyPort: tr("app.settings.error.last_proxy_port")
            case nil: nil
            }
        }
        set { settingsFailure = newValue.map(SettingsFailure.message) }
    }

    @Published var settingsSavedMessage: String?
    var lastSyncedEditableSettings: EditableSettingsSnapshot?
    var suppressSettingsPersistence = false

    var statusText: String {
        switch runtimeVisualStatus {
        case .starting: "Starting"
        case .failed: "Failed"
        case .stopped: "Stopped"
        case .runningHealthy, .runningDegraded: "Running"
        }
    }

    var runtimeVisualStatus: RuntimeVisualStatus {
        if lifecycle.phase == .connecting { return .starting }
        if lifecycle.phase == .failed { return .failed }
        guard self.isRuntimeRunning else { return .stopped }
        switch self.apiStatus {
        case .healthy: return .runningHealthy
        case .failed: return .failed
        case .degraded, .unknown: return .runningDegraded
        }
    }

    var isExternalControllerWildcardIPv4: Bool {
        guard let host = self.controllerHost(from: self.externalControllerDisplay) else {
            return false
        }
        return host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "0.0.0.0"
    }

    var isRuntimeRunning: Bool {
        lifecycle.running(localProcess: processManager.isRunning, remote: isRemoteTarget,
                          health: apiStatus, hasConfig: lastSyncedEditableSettings != nil)
    }

    var menuBarSymbolName: String {
        switch self.runtimeVisualStatus {
        case .runningHealthy: "bolt.horizontal.circle.fill"
        case .runningDegraded: "bolt.horizontal.circle"
        case .starting: "clock.arrow.circlepath"
        case .failed: "exclamationmark.triangle.fill"
        case .stopped: "bolt.slash.circle"
        }
    }

    var statusBarDisplayMode: StatusBarDisplayMode {
        get { StatusBarDisplayMode(rawValue: self.statusBarDisplayModeRaw) ?? .iconOnly }
        set {
            guard self.statusBarDisplayModeRaw != newValue.rawValue else { return }
            self.statusBarDisplayModeRaw = newValue.rawValue
            self.refreshMenuBarDisplaySnapshotIfNeeded()
            self.updateDataAcquisitionPolicy()
            if newValue != .iconOnly {
                self.flushPendingTrafficSnapshotIfNeeded(immediately: true)
            }
        }
    }

    var menuBarSpeedLines: MenuBarSpeedLines {
        guard self.isRuntimeRunning else { return .zero }

        let up = self.compactMenuBarRate(max(0, self.traffic.up))
        let down = self.compactMenuBarRate(max(0, self.traffic.down))
        return MenuBarSpeedLines(up: "\(up)↑", down: "\(down)↓")
    }

    private var computedMenuBarDisplay: MenuBarDisplay {
        let mode = self.statusBarDisplayMode
        return MenuBarDisplay(
            mode: mode,
            symbolName: mode == .speedOnly ? nil : self.menuBarSymbolName,
            speedLines: mode == .iconOnly ? nil : self.menuBarSpeedLines,
            isRunning: self.isRuntimeRunning,
            isTunEnabled: self.isTunEnabled)
    }

    func compactMenuBarRate(_ bytesPerSecond: Int64) -> String {
        let normalizedBytes = max(0, bytesPerSecond)
        guard normalizedBytes > 0 else { return "0K" }
        var value = Double(normalizedBytes) / 1024
        let units = ["K", "M", "G", "T"]
        var unitIndex = 0
        while value >= 1000, unitIndex < units.count - 1 {
            value /= 1024
            unitIndex += 1
        }
        let format = value < 10 ? "%.2f%@" : (value < 100 ? "%.1f%@" : "%.0f%@")
        return String(format: format, min(value, 999), units[unitIndex])
    }

    func refreshMenuBarDisplaySnapshotIfNeeded() {
        let next = self.computedMenuBarDisplay
        guard next != self.menuBarDisplaySnapshot else { return }
        self.menuBarDisplaySnapshot = next
    }

    var isRemoteTarget: Bool {
        !self.remoteMachineStore.activeTarget.isLocal
    }

    var isModeSwitchEnabled: Bool {
        (self.isRemoteTarget || self.canEditCoreFlags) && self.apiStatus == .healthy && !self.isQuickRuleSaving
    }

    var isTunToggleEnabled: Bool {
        self.isRuntimeRunning && (self.isRemoteTarget || self.canEditCoreFlags) && !self.isCoreActionProcessing && !self.isTunSyncing
    }

    var autoStartCoreEnabled: Bool {
        get { self.autoStartCore }
        set { self.autoStartCore = newValue }
    }

    var isCoreActionProcessing: Bool {
        self.lifecycle.isBusy
    }

    var primaryCoreActionLabel: String {
        if self.isCoreActionProcessing {
            return tr("app.primary.processing")
        }
        return self.isRuntimeRunning ? tr("app.primary.restart") : tr("app.primary.start")
    }

    var primaryCoreActionIconName: String {
        if self.isCoreActionProcessing {
            return "hourglass"
        }
        return self.isRuntimeRunning ? "arrow.clockwise" : "play.fill"
    }

    var isPrimaryCoreActionEnabled: Bool {
        !self.isCoreActionProcessing
    }

    let processManager: any MihomoControlling
    let configService: ConfigService
    let systemProxyService: any SystemProxyServicing
    let tunPermissionService: TunPermissionService
    let launchAtLoginService: AppLaunchService
    let workingDirectoryManager: WorkingDirectoryManager
    let networkReachabilityMonitor: NetworkReachabilityMonitor
    let ssidMonitorService: SSIDMonitorService
    let remoteMachineStore: RemoteMachineStore
    let proxyGroupIconCache: ProxyGroupIconCache
    var managedProxyTarget: ManagedProxyTarget?
    var localCoreExitGeneration = 0
    var localSettingsBeforeRemoteSwitch: EditableSettingsSnapshot?
    let controllerSession = ControllerSessionCoordinator()
    var controllerSessionID: UUID { controllerSession.id }
    let controllerURLSession: URLSession?
    var apiClient: MihomoAPIService?

    let streamCoordinator = StreamCoordinator()
    var networkAutoStopTask: Task<Void, Never>?
    var networkAutoStartTask: Task<Void, Never>?
    var coreUpgradeFeedbackClearTask: Task<Void, Never>?
    var geoUpdateFeedbackClearTask: Task<Void, Never>?
    var configDirectoryMonitor: ConfigDirectoryMonitor?
    var trafficDecodeTask: Task<Void, Never>?
    var mihomoLogFlushTask: Task<Void, Never>?
    var autoStartTask: Task<Void, Never>?
    var configDirectoryDebounceTask: Task<Void, Never>?
    var providerRefreshGeneration: Int = 0
    var lastTrafficSampleAt: Date?
    var lastTrafficDecodeAt: Date = .distantPast
    var lastSavedSystemProxyExceptions: [String] = []
    var pendingTrafficPayload: Data?
    var pendingMihomoLogs: [AppErrorLogEntry] = []
    var modeSwitchInFlight = false

    var proxyProvidersAPIUnavailableLogged = false
    var lastAPIRefreshErrorFingerprint: String?
    var didStart = false
    var configFileSignatureSnapshot: [String: String] = [:]
    var configDirectoryMutationGeneration: UInt64 = 0
    var pendingConfigChangeRestart = false
    var isLatestAppReleaseCheckInFlight = false
    var nextAutomaticAppReleaseCheck: ContinuousClock.Instant?

    let defaults: UserDefaults
    @AppStorage("miholens.auto.start.core") var autoStartCore: Bool = false
    @AppStorage("miholens.ssid.strategy.enabled") var ssidStrategyEnabledStorage: Bool = false
    @AppStorage("miholens.statusbar.display.mode") private var statusBarDisplayModeRaw: String = StatusBarDisplayMode
        .iconOnly.rawValue
    @AppStorage("miholens.proxy.node.fold_timeouts") var foldTimeoutNodes = true
    let selectedConfigKey = "miholens.config.selected.filename"
    let legacySelectedConfigKey = "miholens.config.selected"
    let remoteConfigSourcesKey = "miholens.config.remote.sources.v1"
    let remoteConfigSubscriptionsKey = "miholens.config.remote.subscriptions.v2"
    let lastSuccessfulConfigPathKey = "miholens.last.success.config.path"
    let editableSettingsSnapshotKey = "miholens.settings.editable.snapshot.v1"
    let systemProxyEnabledOnQuitKey = "miholens.system_proxy.enabled_on_quit"
    let relaunchStartCoreOnceKey = "miholens.relaunch.start_core_once"
    let relaunchTunEnabledOnceKey = "miholens.relaunch.tun_enabled_once"
    let systemProxyExceptionsKey = "miholens.system_proxy.exceptions.v1"
    var tunProcessAwaitingRestart: CoreLifecycleStatus?
    let ssidStrategyRulesKey = "miholens.ssid.strategy.rules.v1"
    let uiLanguageKey = "miholens.ui.language"
    private static let trafficStatisticsEnabledKey = "miholens.traffic_statistics.enabled"
    let appearanceModeKey = "miholens.ui.appearance.mode"
    let appIconVariantKey = "miholens.ui.app_icon.variant"

    let maxInMemoryLogEntries = 5000
    let hiddenPanelMaxInMemoryLogEntries = 20

    let maxBufferedMihomoLogEntries = 40
    let historyMaxPoints = 60
    let mihomoLogFlushIntervalNanoseconds: UInt64 = 150_000_000
    let foregroundMediumFrequencyIntervalNanoseconds: UInt64 = 4_000_000_000
    let backgroundMediumFrequencyIntervalNanoseconds: UInt64 = 12_000_000_000
    let foregroundLowFrequencyPrimaryTabsIntervalNanoseconds: UInt64 = 20_000_000_000
    let foregroundLowFrequencyOtherTabsIntervalNanoseconds: UInt64 = 45_000_000_000
    let backgroundLowFrequencyIntervalNanoseconds: UInt64 = 120_000_000_000
    let trafficPublishIntervalNanoseconds: UInt64 = 500_000_000

    static let builtInHealthcheckURL = "https://www.gstatic.com/generate_204"
    static let cloudflareHealthcheckURL = "https://cp.cloudflare.com/generate_204"
    let customHealthcheckURLKey = "miholens.proxy.healthcheck.url.v1"

    var defaultHealthcheckURL: String {
        let trimmed = self.customHealthcheckURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URLComponents(string: trimmed)?.url,
           let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
           url.host?.isEmpty == false {
            return trimmed
        }
        return Self.builtInHealthcheckURL
    }

    @discardableResult
    func updateCustomHealthcheckURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            self.customHealthcheckURL = ""
            self.defaults.removeObject(forKey: self.customHealthcheckURLKey)
            self.settingsErrorMessage = nil
            self.settingsSavedMessage = self.tr("ui.settings.test_url_saved")
            self.scheduleSettingsFeedbackAutoClearIfNeeded(message: self.settingsSavedMessage ?? "")
            return true
        }
        guard !trimmed.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              let url = URLComponents(string: trimmed)?.url,
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host?.isEmpty == false else {
            self.settingsSavedMessage = nil
            self.settingsErrorMessage = self.tr("ui.settings.test_url_invalid")
            return false
        }
        self.customHealthcheckURL = trimmed
        self.defaults.set(trimmed, forKey: self.customHealthcheckURLKey)
        self.settingsErrorMessage = nil
        self.settingsSavedMessage = self.tr("ui.settings.test_url_saved")
        self.scheduleSettingsFeedbackAutoClearIfNeeded(message: self.settingsSavedMessage ?? "")
        return true
    }

    let defaultHealthcheckTimeoutMilliseconds = 5000
    var currentConnectionsStreamIntervalMilliseconds: Int?
    var currentLogsStreamLevel: String?
    var miholensLogFileURL: URL?
    var mihomoLogFileURL: URL?
    var miholensLogStore: AppLogStore?
    var mihomoLogStore: AppLogStore?
    var didAttemptAutoStart = false
    var didCheckSystemProxyConsistencyOnLaunch = false
    var lastCoreFailureAlertKey: String?
    var lastCoreFailureAlertAt: Date?
    let coreFailureAlertThrottleInterval: TimeInterval = 20
    var networkReachabilityStatus: NetworkReachabilityStatus = .unknown
    var shouldResumeCoreAfterNetworkRecovery = false
    var isNetworkReachabilityMonitoring = false
    var isSSIDStrategyMonitoring = false
    var pendingCoreFeatureRecoveryState: CoreFeatureRecoveryState?
    var remoteConfigSubscriptions: [String: RemoteConfigSubscription] = [:]
    var ssidStrategyLastLogFingerprint: String?
    var pendingSSIDBindingConfigFileName: String?
    var ssidStrategyApplyTask: Task<Void, Never>?
    var remoteConfigAutoUpdateTask: Task<Void, Never>?
    var remoteConfigMenuRefreshTask: Task<Void, Never>?
    var externalControllerWarningKeys: Set<String> = []
    let streamJSONDecoder = JSONDecoder()
    let initialNoCoreSetupGuideShownKey = "miholens.core.install.guide.shown.v1"
    let bundlesMihomoCore: Bool
    var didPresentInitialNoCoreSetupGuide = false

    init(dependencies: AppDependencies, defaults: UserDefaults = .standard, controllerURLSession: URLSession? = nil) {
        self.controllerURLSession = controllerURLSession
        self.defaults = defaults
        self.quitBehavior = defaults.string(forKey: Self.quitBehaviorKey).flatMap(QuitBehavior.init(rawValue:)) ?? .stopCore
        self.autoCloseConnectionsOnSwitch = defaults.object(forKey: Self.autoCloseConnectionsKey) as? Bool ?? true
        self.trafficStatisticsEnabled = defaults.object(forKey: Self.trafficStatisticsEnabledKey) as? Bool ?? true
        self.trafficStatisticsCollector = TrafficStatisticsCollector(databaseURL:
            dependencies.workingDirectoryManager.rootDirectoryURL.appendingPathComponent("traffic-stats.sqlite"))
        self.processManager = dependencies.processManager
        self.configService = dependencies.configService
        self.systemProxyService = dependencies.systemProxyService
        self.tunPermissionService = dependencies.tunPermissionService
        self.launchAtLoginService = dependencies.launchAtLoginService
        self.workingDirectoryManager = dependencies.workingDirectoryManager
        self.networkReachabilityMonitor = dependencies.networkReachabilityMonitor
        self.ssidMonitorService = dependencies.ssidMonitorService
        self.remoteMachineStore = dependencies.remoteMachineStore
        self.proxyGroupIconCache = dependencies.proxyGroupIconCache
        self.miholensLogStore = dependencies.miholensLogStore
        self.mihomoLogStore = dependencies.mihomoLogStore
        self.miholensLogFileURL = dependencies.miholensLogStore.logFileURL
        self.mihomoLogFileURL = dependencies.mihomoLogStore.logFileURL
        self.bundlesMihomoCore = Self.resolveBundledMihomoCoreFlag()
        self.uiLanguage = loadPersistedUILanguage()
        self.appearanceMode = loadPersistedAppearanceMode()
        self.appIconVariant = loadPersistedAppIconVariant()
        self.customHealthcheckURL = defaults.string(forKey: self.customHealthcheckURLKey) ?? ""
        applyAppAppearance()
        applyAppIcon(syncBundleIcon: false)
        configureStreamCoordinator()
        refreshLaunchAtLoginStatus()
        self.configureManagedProcessCallbacks()
    }

    isolated deinit {
        self.cancelOwnedTasks()
    }
}
