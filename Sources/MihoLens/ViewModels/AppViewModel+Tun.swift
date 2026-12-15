import AppKit
import Foundation

enum TunModeError: LocalizedError {
    case runtimeStateMismatch(expected: Bool)

    var errorDescription: String? {
        switch self {
        case let .runtimeStateMismatch(expected):
            "TUN runtime state mismatch. expected=\(expected)"
        }
    }
}

@MainActor
extension AppViewModel {
    func toggleTunMode(_ enabled: Bool) async {
        guard enabled != isTunEnabled else { return }
        await setTunMode(enabled, stack: nil)
    }

    static let mipsStackMinimumCoreVersion = "1.19.31"

    var isMipsStackSupported: Bool {
        guard let current = AppSemanticVersion(self.version),
              let minimum = AppSemanticVersion(Self.mipsStackMinimumCoreVersion)
        else {
            return false
        }
        return current >= minimum
    }

    func selectTunStack(_ stack: String) async {
        guard !isTunSyncing else { return }

        if stack.caseInsensitiveCompare("mips") == .orderedSame, !self.isMipsStackSupported {
            let detail = tr("app.tun.mips_requires_upgrade", Self.mipsStackMinimumCoreVersion)
            self.statusItemBanner = StatusItemBanner(
                symbolName: "exclamationmark.triangle.fill",
                title: tr("ui.quick.tun_mode"),
                primaryDetail: detail,
                secondaryDetail: nil)
            appendLog(level: "warning", message: detail)
            return
        }

        if isTunEnabled, tunStack?.caseInsensitiveCompare(stack) == .orderedSame {
            return
        }

        await setTunMode(true, stack: stack.lowercased())
    }

    private func setTunMode(_ enabled: Bool, stack: String?) async {
        guard isTunToggleEnabled, !isProxyProviderSaving else { return }
        isTunSyncing = true
        defer { isTunSyncing = false }
        do {
            if isRemoteTarget {
                try await patchTunConfig(enable: enabled, stack: stack)
                try await verifyTunRuntimeState(expectedEnabled: enabled)
            } else {
                guard let baseline = appliedProviderConfig,
                      baseline.status == processManager.status, isSelectedRoutingConfig(baseline.url),
                      try NativeConfigTransaction.original(at: baseline.url) == baseline.data else {
                    throw QuickRuleError.contextChanged
                }
                if enabled {
                    let session = controllerSessionID
                    let granted = try await ensureTunPermissions(requestIfMissing: true)
                    guard isCurrentControllerSession(session), baseline.status == processManager.status,
                          isSelectedRoutingConfig(baseline.url),
                          try NativeConfigTransaction.original(at: baseline.url) == baseline.data else {
                        throw QuickRuleError.contextChanged
                    }
                    guard try await confirmTunRestartIfNeeded(granted: granted, baseline: baseline, confirm: {
                        runModalAlert(style: .warning, message: tr("app.tun.restart.title"),
                                      informative: tr("app.tun.restart.detail"),
                                      buttons: [tr("app.primary.restart"), tr("ui.action.cancel")]) == .alertFirstButtonReturn
                    }, restart: { await restartCore() }) else { return }
                }
                var fields: [String: ConfigPatchValue] = ["enable": .bool(enabled)]
                if let stack { fields["stack"] = .string(stack) }
                else if enabled, let preferred = await preferredTunStack() { fields["stack"] = .string(preferred) }
                isTunSyncing = false
                guard await saveLocalCoreSettings(["tun": .object(fields)], label: stack == nil ? "tun.enable" : "tun.stack") else {
                    if let message = settingsErrorMessage { showTunFailure(message) }
                    return
                }
            }
            if let stack { appendLog(level: "info", message: tr("log.tun.stack_changed", stack)) }
            else { appendLog(level: "info", message: tr("log.tun.toggled", enabled ? tr("log.tun.enabled") : tr("log.tun.disabled"))) }
        } catch {
            let message = tr("log.tun.toggle_failed", tunErrorMessage(error))
            appendLog(level: "error", message: message)
            showTunFailure(message)
            if isRuntimeRunning { await refreshTunStatusFromRuntimeConfig() }
        }
    }

    // Granting permissions on disk cannot change an already running process. If the
    // user declines, remember exactly that process so the next click offers a restart.
    func confirmTunRestartIfNeeded(granted: Bool, baseline: AppliedProviderConfig,
                                   confirm: () -> Bool, restart: () async -> Void) async throws -> Bool {
        if granted { tunProcessAwaitingRestart = baseline.status }
        guard tunProcessAwaitingRestart == baseline.status else { return true }
        guard confirm() else { return false }
        guard !isRemoteTarget, processManager.status == baseline.status, isSelectedRoutingConfig(baseline.url),
              try NativeConfigTransaction.original(at: baseline.url) == baseline.data else {
            throw QuickRuleError.contextChanged
        }
        isTunSyncing = false
        await restart()
        isTunSyncing = true
        guard !isRemoteTarget, processManager.isRunning, processManager.status != baseline.status,
              appliedProviderConfig?.url == baseline.url, appliedProviderConfig?.data == baseline.data,
              isSelectedRoutingConfig(baseline.url) else { throw QuickRuleError.contextChanged }
        tunProcessAwaitingRestart = nil
        return true
    }

    private func showTunFailure(_ message: String) {
        statusItemBanner = StatusItemBanner(symbolName: "exclamationmark.triangle.fill",
            title: tr("ui.quick.tun_mode"), primaryDetail: message, secondaryDetail: nil)
    }

    func validateTunPermissionsOnStartup() async {
        guard isTunEnabled else { return }
        do {
            try await self.ensureTunPermissions(requestIfMissing: false)
        } catch {
            if isRuntimeRunning {
                try? await self.patchTunConfig(enable: false)
            }
            isTunEnabled = false
            persistEditableSettingsSnapshot()
            appendLog(level: "warning", message: tr("log.tun.startup_disabled"))
        }
    }

    func tunErrorMessage(_ error: Error) -> String {
        if let permissionError = error as? TunPermissionServiceError {
            switch permissionError {
            case .coreBinaryNotFound, .coreBinaryNotExecutable:
                return tr("app.tun.error.binary_not_found", workingDirectoryManager.coreDirectoryURL.path)
            case .permissionMissing:
                return tr("app.tun.error.permission_missing")
            case .authorizationCancelled:
                return tr("app.tun.error.authorization_cancelled")
            case let .authorizationFailed(message):
                return tr("app.tun.error.authorization_failed", message)
            case .permissionVerificationFailed:
                return tr("app.tun.error.permission_verify_failed")
            }
        }

        if let tunModeError = error as? TunModeError {
            switch tunModeError {
            case .runtimeStateMismatch:
                return tr("app.tun.error.runtime_state_mismatch")
            }
        }

        if let apiError = error as? APIError,
           case .statusCode = apiError
        {
            return tr("app.tun.error.patch_failed", apiError.localizedDescription)
        }

        return error.localizedDescription
    }

    func resolvedMihomoBinaryPath() -> String? {
        if let detected = processManager.detectedBinaryPath,
           !detected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return detected
        }

        let current = mihomoBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if current.isEmpty || current == "-" {
            return nil
        }
        return current
    }

    @discardableResult
    func ensureTunPermissions(requestIfMissing: Bool) async throws -> Bool {
        guard let binaryPath = resolvedMihomoBinaryPath() else {
            throw TunPermissionServiceError.coreBinaryNotFound
        }

        do {
            try self.tunPermissionService.validateCurrentPermissions(binaryPath: binaryPath)
            return false
        } catch TunPermissionServiceError.permissionMissing {
            guard requestIfMissing else {
                throw TunPermissionServiceError.permissionMissing
            }
            appendLog(level: "info", message: tr("log.tun.permission_requesting"))
            try await self.tunPermissionService.grantPermissions(binaryPath: binaryPath)
            appendLog(level: "info", message: tr("log.tun.permission_granted"))
            return true
        }
    }

    func applyTunRuntimeChange(enabled: Bool) async throws {
        guard self.isRemoteTarget || self.isRuntimeRunning else { return }
        try await self.patchTunConfig(enable: enabled)
        try await self.verifyTunRuntimeState(expectedEnabled: enabled)
    }

    func verifyTunRuntimeState(expectedEnabled: Bool) async throws {
        let config = try await fetchRuntimeConfigSnapshot()
        let actual = config.tunEnabled ?? false
        if actual != expectedEnabled {
            throw TunModeError.runtimeStateMismatch(expected: expectedEnabled)
        }
    }

    func patchTunConfig(enable: Bool, stack: String? = nil) async throws {
        let client = try clientOrThrow()
        var tunBody: [String: JSONValue] = ["enable": .bool(enable)]

        if let stack {
            tunBody["stack"] = .string(stack)
        } else if enable, let preferred = await self.preferredTunStack() {
            tunBody["stack"] = .string(preferred)
        }

        try await client.requestNoResponse(.patchConfigs(body: ["tun": .object(tunBody)]))
    }

    func preferredTunStack() async -> String? {
        guard !isRemoteTarget, let data = appliedProviderConfig?.data else { return nil }
        return await Task.detached(priority: .userInitiated) {
            NativeCoreSettingsService.tunPreferences(in: data).stack == nil ? "mixed" : nil
        }.value
    }

    func refreshTunStatusFromRuntimeConfig() async {
        do {
            let config = try await fetchRuntimeConfigSnapshot()
            if let tunEnabled = config.tunEnabled, isTunEnabled != tunEnabled {
                isTunEnabled = tunEnabled
                persistEditableSettingsSnapshot()
            }
        } catch {}
    }
}
