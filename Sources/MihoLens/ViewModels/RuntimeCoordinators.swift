import Foundation

struct CoreLifecycleCoordinator {
    enum Writer { case rules, dns, sniffer, providers, replacement, restore }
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
    private(set) var id = UUID()
    var selectionGeneration = 0
    var providerRefreshTask: Task<Void, Never>?
    var proxyPortsAutoSaveTask: Task<Void, Never>?
    var deferredEditableSettingsOverlayTask: Task<Void, Never>?
    var startupRefreshTask: Task<Void, Never>?
    var settingsFeedbackClearTask: Task<Void, Never>?
    var coreVersionRefreshTask: Task<Void, Never>?

    func invalidate() {
        id = UUID()
        providerRefreshTask?.cancel()
        providerRefreshTask = nil
        proxyPortsAutoSaveTask?.cancel()
        proxyPortsAutoSaveTask = nil
        deferredEditableSettingsOverlayTask?.cancel()
        deferredEditableSettingsOverlayTask = nil
        startupRefreshTask?.cancel()
        startupRefreshTask = nil
        settingsFeedbackClearTask?.cancel()
        settingsFeedbackClearTask = nil
        coreVersionRefreshTask?.cancel()
        coreVersionRefreshTask = nil
    }
}
