import Foundation

struct CoreLifecycleCoordinator {
    enum Writer { case rules, dns, sniffer, coreFlag, providers, replacement, restore }
    enum Phase { case idle, connecting, failed }
    var writer: Writer?
    var action: CoreActionState = .idle
    var phase: Phase = .idle
    var pendingSelection: URL?
    var isBusy: Bool { action != .idle || writer != nil }

    func running(localProcess: Bool, remote: Bool, health: APIHealth, hasConfig: Bool) -> Bool {
        if !remote { return localProcess }
        return health == .healthy || (health == .degraded && hasConfig)
    }

    @MainActor
    static func waitForController(_ client: MihomoAPIService, process: any MihomoControlling,
                                  expected: CoreLifecycleStatus, timeout: Duration = .seconds(10)) async throws {
        let deadline = ContinuousClock.now + timeout
        while true {
            try Task.checkCancellation()
            guard process.isRunning, process.status == expected else { throw URLError(.networkConnectionLost) }
            do {
                let _: ConfigSnapshot = try await client.request(.getConfigs)
                guard process.isRunning, process.status == expected else { throw URLError(.networkConnectionLost) }
                return
            } catch {
                if Self.isNonRetryableReadinessError(error) { throw error }
                guard ContinuousClock.now < deadline else { throw error }
                try await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private static func isNonRetryableReadinessError(_ error: Error) -> Bool {
        switch error {
        case APIError.invalidURL:
            true
        case let APIError.statusCode(code, _):
            code == 401 || code == 403
        default:
            false
        }
    }
}

@MainActor
final class ControllerSessionCoordinator {
    let routeChecklist = RouteChecklist()
    private(set) var id = UUID()
    var selectionGeneration = 0
    var providerRefreshTask: Task<Void, Never>?
    var proxyPortsAutoSaveTask: Task<Void, Never>?
    var startupRefreshTask: Task<Void, Never>?
    var settingsFeedbackClearTask: Task<Void, Never>?
    var coreVersionRefreshTask: Task<Void, Never>?
    var coreVersionRead: CoreVersionRead?
    var proxyProviderMetadata: ProxyProviderMetadata?

    struct ProxyProviderMetadata {
        let client: MihomoAPIService
        let generation: Int
        let providers: [String: ProviderDetail]
    }

    struct CoreVersionRead {
        let id: UUID
        let client: MihomoAPIService
        // nil while the read is in flight; otherwise this is the earliest automatic retry.
        var nextCheck: ContinuousClock.Instant?
    }

    func invalidate() {
        routeChecklist.clear()
        id = UUID()
        providerRefreshTask?.cancel()
        providerRefreshTask = nil
        proxyPortsAutoSaveTask?.cancel()
        proxyPortsAutoSaveTask = nil
        startupRefreshTask?.cancel()
        startupRefreshTask = nil
        settingsFeedbackClearTask?.cancel()
        settingsFeedbackClearTask = nil
        coreVersionRefreshTask?.cancel()
        coreVersionRefreshTask = nil
        coreVersionRead = nil
        proxyProviderMetadata = nil
    }
}
