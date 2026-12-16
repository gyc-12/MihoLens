import Foundation

@MainActor
extension AppViewModel {
    func invalidateControllerSession() {
        controllerSession.invalidate()
        clearSettingsFeedback()
        coreUpgradeFeedbackClearTask?.cancel()
        coreUpgradeFeedbackClearTask = nil
        geoUpdateFeedbackClearTask?.cancel()
        geoUpdateFeedbackClearTask = nil
        coreUpgradeState = .idle
        geoUpdateState = .idle
    }

    func upgradeCore() async {
        guard !self.isCoreUpgradeInFlight, !Task.isCancelled else { return }
        let session = controllerSessionID
        controllerSession.coreVersionRefreshTask?.cancel()
        controllerSession.coreVersionRefreshTask = nil
        controllerSession.coreVersionRead = nil

        self.coreUpgradeFeedbackClearTask?.cancel()
        self.coreUpgradeFeedbackClearTask = nil
        self.coreUpgradeState = .running

        let state: CoreUpgradeState
        do {
            let response: CoreUpgradeResponse = try await self.clientOrThrow().request(.upgradeCore)
            state = self.coreUpgradeState(from: response)
        } catch {
            state = self.coreUpgradeState(from: error)
        }
        guard session == controllerSessionID else { return }
        self.applyCoreUpgradeState(Task.isCancelled ? .idle : state)
    }

    func upgradeGeo() async {
        guard !self.isGeoUpdateInFlight, !Task.isCancelled else { return }
        let session = controllerSessionID

        self.geoUpdateFeedbackClearTask?.cancel()
        self.geoUpdateFeedbackClearTask = nil
        self.geoUpdateState = .updating

        let state: GeoUpdateState
        do {
            try await self.clientOrThrow().requestNoResponse(.upgradeGeo)
            state = .succeeded
        } catch {
            state = .failed(message: self.geoUpdateFailureMessage(from: error))
        }
        guard session == controllerSessionID else { return }
        self.applyGeoUpdateState(Task.isCancelled ? .idle : state)
    }

    func flushFakeIPCache() async {
        await runNoResponseAction(tr("log.action_name.flush_fakeip_cache")) {
            try await self.clientOrThrow().requestNoResponse(.flushFakeIPCache)
        }
    }

    func flushDNSCache() async {
        await runNoResponseAction(tr("log.action_name.flush_dns_cache")) {
            try await self.clientOrThrow().requestNoResponse(.flushDNSCache)
        }
    }

    var isCoreUpgradeInFlight: Bool {
        if case .running = self.coreUpgradeState {
            return true
        }
        return false
    }

    var isGeoUpdateInFlight: Bool {
        if case .updating = self.geoUpdateState {
            return true
        }
        return false
    }

    private func applyCoreUpgradeState(_ state: CoreUpgradeState) {
        self.coreUpgradeState = state

        switch state {
        case .idle, .running:
            return
        case .succeeded:
            self.appendLog(level: "info", message: tr("log.core_upgrade.updated"))
            self.scheduleCoreVersionRefresh()
        case let .alreadyLatest(version):
            if let version, !version.isEmpty {
                self.version = AppSemanticVersion.normalizedDisplayVersion(from: version)
                self.appendLog(level: "info", message: tr("log.core_upgrade.latest_version", self.version))
            } else {
                self.appendLog(level: "info", message: tr("log.core_upgrade.latest"))
            }
        case let .failed(message):
            self.appendLog(level: "error", message: tr("log.core_upgrade.failed", message))
        }

        self.scheduleCoreUpgradeFeedbackAutoClear()
    }

    private func applyGeoUpdateState(_ state: GeoUpdateState) {
        self.geoUpdateState = state

        switch state {
        case .idle, .updating:
            return
        case .succeeded:
            self.appendLog(level: "info", message: tr("log.geo_update.updated"))
        case let .failed(message):
            self.appendLog(level: "error", message: tr("log.geo_update.failed", message))
        }

        self.scheduleGeoUpdateFeedbackAutoClear()
    }

    private func scheduleCoreUpgradeFeedbackAutoClear() {
        let session = controllerSessionID
        self.coreUpgradeFeedbackClearTask?.cancel()
        self.coreUpgradeFeedbackClearTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 4_000_000_000)
            } catch {
                return
            }

            guard let self, self.isCurrentControllerSession(session) else { return }
            guard !self.isCoreUpgradeInFlight else { return }
            self.coreUpgradeState = .idle
        }
    }

    private func scheduleGeoUpdateFeedbackAutoClear() {
        let session = controllerSessionID
        self.geoUpdateFeedbackClearTask?.cancel()
        self.geoUpdateFeedbackClearTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 4_000_000_000)
            } catch {
                return
            }

            guard let self, self.isCurrentControllerSession(session) else { return }
            guard !self.isGeoUpdateInFlight else { return }
            self.geoUpdateState = .idle
        }
    }

    private func scheduleCoreVersionRefresh() {
        guard let client = apiClient else { return }
        let session = controllerSessionID
        controllerSession.coreVersionRefreshTask = Task { [weak self] in
            defer {
                if let self, self.isCurrentControllerSession(session) { self.controllerSession.coreVersionRefreshTask = nil }
            }
            do {
                try await Task.sleep(for: .milliseconds(750))
                guard let self, self.isCurrentControllerSession(session) else { return }
                await self.refreshCoreVersion(client: client, force: true)
            } catch {
                // A periodic refresh can still update the version if the core is restarting.
            }
        }
    }

    func refreshCoreVersion(client: MihomoAPIService, force: Bool = false) async {
        guard !Task.isCancelled, !self.isCoreUpgradeInFlight, self.apiClient === client else { return }
        if let current = controllerSession.coreVersionRead, current.client === client {
            guard let nextCheck = current.nextCheck, force || ContinuousClock.now >= nextCheck else { return }
        }
        let id = UUID()
        controllerSession.coreVersionRead = .init(id: id, client: client)
        defer {
            if controllerSession.coreVersionRead?.id == id, controllerSession.coreVersionRead?.nextCheck == nil {
                controllerSession.coreVersionRead = nil
            }
        }

        let info: VersionInfo? = try? await client.request(.version)
        guard !Task.isCancelled, controllerSession.coreVersionRead?.id == id, self.apiClient === client else { return }
        controllerSession.coreVersionRead?.nextCheck = ContinuousClock.now + .seconds(info == nil ? 4 : 60)
        guard let info else { return }
        if self.version != info.version { self.version = info.version }
        if case let .remote(machine) = self.remoteMachineStore.activeTarget,
           let status = self.remoteMachineStore.machineStatuses[machine.id],
           status.isConnected, status != .connected(version: info.version) {
            self.remoteMachineStore.machineStatuses[machine.id] = .connected(version: info.version)
        }
    }

    private func coreUpgradeState(from response: CoreUpgradeResponse) -> CoreUpgradeState {
        if let status = response.status?.trimmedNonEmpty,
           status.caseInsensitiveCompare("ok") == .orderedSame
        {
            return .succeeded
        }

        if let message = response.message?.trimmedNonEmpty {
            return self.coreUpgradeState(fromMessage: message)
        }

        return .failed(message: tr("ui.common.unknown"))
    }

    private func coreUpgradeState(from error: Error) -> CoreUpgradeState {
        if let apiError = error as? APIError,
           case let .statusCode(_, responseBody) = apiError
        {
            if let data = responseBody.data(using: .utf8),
               let response = try? JSONDecoder().decode(CoreUpgradeResponse.self, from: data)
            {
                let state = self.coreUpgradeState(from: response)
                if case let .failed(message) = state, message == tr("ui.common.unknown") {
                    return self.coreUpgradeState(fromMessage: responseBody)
                }
                return state
            }

            return self.coreUpgradeState(fromMessage: responseBody)
        }

        return self.coreUpgradeState(fromMessage: error.localizedDescription)
    }

    private func geoUpdateFailureMessage(from error: Error) -> String {
        let raw: String = if let apiError = error as? APIError,
                             case let .statusCode(_, responseBody) = apiError
        {
            responseBody
        } else {
            error.localizedDescription
        }

        let trimmed = raw.trimmed
        return trimmed.isEmpty ? tr("ui.common.unknown") : trimmed
    }

    private func coreUpgradeState(fromMessage message: String) -> CoreUpgradeState {
        let trimmedMessage = message.trimmed
        guard !trimmedMessage.isEmpty else {
            return .failed(message: tr("ui.common.unknown"))
        }

        if self.isAlreadyLatestCoreUpgradeMessage(trimmedMessage) {
            return .alreadyLatest(version: self.latestVersion(in: trimmedMessage))
        }

        return .failed(message: trimmedMessage)
    }

    private func isAlreadyLatestCoreUpgradeMessage(_ message: String) -> Bool {
        message.range(
            of: "already using latest version",
            options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    private func latestVersion(in message: String) -> String? {
        let pattern = #"v?\d+(?:\.\d+)+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(message.startIndex..<message.endIndex, in: message)
        guard let match = regex.matches(in: message, range: range).last,
              let swiftRange = Range(match.range, in: message)
        else {
            return nil
        }

        let raw = String(message[swiftRange])
        return AppSemanticVersion.normalizedDisplayVersion(from: raw)
    }
}

extension AppViewModel {
    var currentAppVersionText: String {
        Bundle.main.object(forInfoDictionaryKey: "MihoLensVersion") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "0.1.0"
    }

    var availableAppUpdate: AppReleaseInfo? {
        guard let latestAppReleaseInfo else { return nil }
        guard !latestAppReleaseInfo.isDraft, !latestAppReleaseInfo.isPrerelease else { return nil }
        guard AppSemanticVersion.isNewerRelease(
            tagName: latestAppReleaseInfo.tagName,
            than: self.currentAppVersionText)
        else {
            return nil
        }
        return latestAppReleaseInfo
    }

    var appReleaseIndexURL: URL? {
        URL(string: "https://github.com/gyc-12/MihoLens/releases")
    }

    func refreshLatestAppRelease(
        force: Bool = true,
        now: ContinuousClock.Instant = .now,
        fetch: (String) async throws -> AppReleaseInfo = AppReleaseService.fetchLatestRelease(currentVersion:)
    ) async {
        guard !Task.isCancelled, !self.isLatestAppReleaseCheckInFlight else { return }
        if !force, let next = self.nextAutomaticAppReleaseCheck, now < next { return }

        self.isLatestAppReleaseCheckInFlight = true
        defer { self.isLatestAppReleaseCheckInFlight = false }

        do {
            let release = try await fetch(self.currentAppVersionText)
            guard !Task.isCancelled else { return }
            self.nextAutomaticAppReleaseCheck = now + .seconds(6 * 60 * 60)
            if self.latestAppReleaseInfo != release { self.latestAppReleaseInfo = release }
        } catch {
            guard !Task.isCancelled else { return }
            self.nextAutomaticAppReleaseCheck = now + .seconds(5 * 60)
        }
    }
}
