import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct AIAdvisorSettingsSheetView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    let defaults: UserDefaults
    let keyStore: any AIAdvisorAPIKeyStore
    let previewProvider: ((Bool) throws -> String)?
    let resolveProxyEndpoint: (@MainActor () async -> AIAdvisorProxyEndpoint?)?
    let onSaved: (() -> Void)?
    let service: AIAdvisorService

    @State private var settings: AIAdvisorSettings
    @State private var apiKey = ""
    @State private var models: [String] = []
    @State private var isFetchingModels = false
    @State private var isTesting = false
    @State private var showsPreview = false
    @State private var feedback: String?
    @State private var feedbackIsError = false
    @State private var testResult: AIAdvisorConnectionTestResult?
    @State private var workTask: Task<Void, Never>?
    @State private var endpointGeneration = UUID()

    init(
        defaults: UserDefaults,
        keyStore: any AIAdvisorAPIKeyStore = AIAdvisorKeychain(),
        previewProvider: ((Bool) throws -> String)? = nil,
        resolveProxyEndpoint: (@MainActor () async -> AIAdvisorProxyEndpoint?)? = nil,
        service: AIAdvisorService = AIAdvisorService(),
        onSaved: (() -> Void)? = nil)
    {
        self.defaults = defaults
        self.keyStore = keyStore
        self.previewProvider = previewProvider
        self.resolveProxyEndpoint = resolveProxyEndpoint
        self.service = service
        self.onSaved = onSaved
        self._settings = State(initialValue: AIAdvisorSettings(defaults: defaults))
    }

    private var isBusy: Bool {
        self.isFetchingModels || self.isTesting
    }

    private var endpointIdentity: String {
        (try? self.settings.keychainAccount()) ?? "invalid|\(self.settings.providerProtocol.rawValue)|\(self.settings.trimmedBaseURL)"
    }

    private var previewText: String {
        do {
            if let previewProvider {
                return try previewProvider(self.settings.redactSensitiveData)
            }
            return try AIAdvisorPayloadBuilder.samplePayload(redacted: self.settings.redactSensitiveData).jsonText
        } catch {
            return self.tr("ui.ai_advisor.error.payload_encoding")
        }
    }

    var body: some View {
        ModalSheetContainer(
            title: self.tr("ui.ai_advisor.settings.title"),
            subtitle: self.tr("ui.ai_advisor.settings.subtitle"),
            symbol: "sparkles",
            width: 480,
            height: 620)
        {
            VStack(alignment: .leading, spacing: T.space12) {
                self.presetSection
                self.connectionSection
                self.modelSection
                self.routeSection
                self.redactionSection
                if let feedback {
                    SheetNote(
                        text: feedback,
                        tint: self.feedbackIsError ? self.nativeCritical : self.nativePositive,
                        symbol: self.feedbackIsError ? "exclamationmark.triangle" : "checkmark.circle")
                }
            }
        } footer: {
            HStack(spacing: T.space8) {
                Button(self.tr("ui.ai_advisor.clear_key")) {
                    self.clearKey()
                }
                .appBorderedButtonStyle()
                .disabled(self.isBusy)
                Spacer(minLength: 0)
                if self.isBusy {
                    ProgressView().controlSize(.small)
                }
                Button(self.tr("ui.action.cancel")) {
                    self.dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .appBorderedButtonStyle()
                Button(self.tr("ui.ai_advisor.save")) {
                    self.save()
                }
                .keyboardShortcut(.defaultAction)
                .appBorderedButtonStyle(prominent: true)
                .disabled(self.isBusy)
            }
        }
        .onAppear {
            self.settings = AIAdvisorSettings(defaults: self.defaults)
            self.reloadKeyForCurrentEndpoint()
        }
        .onChange(of: self.endpointIdentity) { _ in
            self.endpointDidChange()
        }
        .onChange(of: self.settings.model) { _ in
            self.testResult = nil
        }
        .onChange(of: self.settings.networkRoute) { _ in
            self.testResult = nil
        }
        .onChange(of: self.apiKey) { _ in
            self.testResult = nil
        }
        .onDisappear {
            self.workTask?.cancel()
            self.workTask = nil
        }
    }

    private var presetSection: some View {
        VStack(alignment: .leading, spacing: T.space6) {
            Text(self.tr("ui.ai_advisor.settings.presets"))
                .font(.app(size: T.FontSize.caption, weight: .semibold))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: T.space6) {
                    ForEach(AIAdvisorPreset.allCases) { preset in
                        let selected = self.isPresetSelected(preset)
                        Button {
                            preset.apply(to: &self.settings)
                            self.models = []
                            self.testResult = nil
                            self.feedback = nil
                        } label: {
                            HStack(spacing: 3) {
                                if selected {
                                    Image(systemName: "checkmark").font(.app(size: 9, weight: .bold))
                                }
                                Text(self.tr(preset.titleKey)).font(.app(size: T.FontSize.caption, weight: .medium))
                            }
                            .padding(.horizontal, T.space6)
                            .padding(.vertical, T.space2)
                            .foregroundStyle(selected ? self.nativeAccent : self.nativeSecondaryLabel)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(selected ? self.nativeAccent.opacity(T.Opacity.tint) : self.nativeBadgeFill))
                        }
                        .buttonStyle(.plain)
                        .help(preset.baseURL)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .appSectionCard(padding: T.space10)
    }

    private var connectionSection: some View {
        VStack(alignment: .leading, spacing: T.space8) {
            AppSectionHeader(self.tr("ui.ai_advisor.settings.endpoint"), symbol: "link")
            Picker(self.tr("ui.ai_advisor.protocol.label"), selection: self.$settings.providerProtocol) {
                ForEach(AIAdvisorProtocol.allCases) { item in
                    Text(self.tr(item.titleKey)).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            LabeledContent(self.tr("ui.ai_advisor.base_url")) {
                TextField("https://api.example.com/v1", text: self.$settings.baseURL)
                    .textFieldStyle(.roundedBorder)
                    .font(.appMono(size: T.FontSize.caption))
            }
            if self.settings.usesInsecureNonLoopbackHTTP {
                SheetNote(
                    text: self.tr("ui.ai_advisor.http_warning"),
                    tint: self.nativeWarning,
                    symbol: "exclamationmark.triangle")
            }

            LabeledContent(self.tr("ui.ai_advisor.api_key")) {
                SecureField("sk-…", text: self.$apiKey)
                    .textFieldStyle(.roundedBorder)
                    .font(.appMono(size: T.FontSize.caption))
            }
            Text(self.tr("ui.ai_advisor.keychain_note"))
                .font(.app(size: T.FontSize.caption))
                .foregroundStyle(self.nativeSecondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .appSectionCard(padding: T.space10)
    }

    private var modelSection: some View {
        VStack(alignment: .leading, spacing: T.space8) {
            AppSectionHeader(self.tr("ui.ai_advisor.settings.model"), symbol: "cpu") {
                Button {
                    self.fetchModels()
                } label: {
                    if self.isFetchingModels {
                        HStack(spacing: T.space4) {
                            ProgressView().controlSize(.mini)
                            Text(self.tr("ui.ai_advisor.models_fetching"))
                        }
                    } else {
                        Label(self.tr("ui.ai_advisor.models_fetch"), systemImage: "arrow.down.circle")
                    }
                }
                .appBorderedButtonStyle()
                .controlSize(.small)
                .disabled(self.isBusy)
            }

            LabeledContent(self.tr("ui.ai_advisor.model_id")) {
                TextField("deepseek-chat", text: self.$settings.model)
                    .textFieldStyle(.roundedBorder)
                    .font(.appMono(size: T.FontSize.caption))
            }

            if !self.models.isEmpty {
                HStack(spacing: T.space6) {
                    Menu {
                        ForEach(self.models.prefix(80), id: \.self) { model in
                            Button(model) {
                                self.settings.model = model
                                self.testResult = nil
                            }
                        }
                    } label: {
                        Label(self.tr("ui.ai_advisor.models_choose", self.models.count), systemImage: "list.bullet")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    Text(self.tr("ui.ai_advisor.models_fetched", self.models.count))
                        .font(.app(size: T.FontSize.caption))
                        .foregroundStyle(self.nativeSecondaryLabel)
                }
            }

            HStack(spacing: T.space8) {
                Button {
                    self.testConnection()
                } label: {
                    if self.isTesting {
                        HStack(spacing: T.space4) {
                            ProgressView().controlSize(.mini)
                            Text(self.tr("ui.ai_advisor.testing"))
                        }
                    } else {
                        Label(self.tr("ui.ai_advisor.test_connection"), systemImage: "waveform.path.ecg")
                    }
                }
                .appBorderedButtonStyle()
                .controlSize(.small)
                .disabled(self.isBusy)

                if let result = self.testResult {
                    VStack(alignment: .leading, spacing: T.space2) {
                        Text(self.tr("ui.ai_advisor.test_success", result.model, result.elapsedMs))
                            .font(.app(size: T.FontSize.caption, weight: .medium))
                            .foregroundStyle(self.nativePositive)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(self.tr("ui.ai_advisor.test_note"))
                            .font(.app(size: T.FontSize.caption))
                            .foregroundStyle(self.nativeSecondaryLabel)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .appSectionCard(padding: T.space10)
    }

    private var routeSection: some View {
        VStack(alignment: .leading, spacing: T.space6) {
            AppSectionHeader(self.tr("ui.ai_advisor.settings.route"), symbol: "arrow.triangle.branch")
            Picker(self.tr("ui.ai_advisor.route.label"), selection: self.$settings.networkRoute) {
                ForEach(AIAdvisorNetworkRoute.allCases) { route in
                    Text(self.tr(route.titleKey)).tag(route)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text(self.tr(self.settings.networkRoute.titleKey + "_hint"))
                .font(.app(size: T.FontSize.caption))
                .foregroundStyle(self.nativeSecondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .appSectionCard(padding: T.space10)
    }

    private var redactionSection: some View {
        VStack(alignment: .leading, spacing: T.space6) {
            Toggle(isOn: self.$settings.redactSensitiveData) {
                Text(self.tr("ui.ai_advisor.redact"))
                    .font(.app(size: T.FontSize.callout, weight: .medium))
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            Text(self.tr("ui.ai_advisor.redact_note"))
                .font(.app(size: T.FontSize.caption))
                .foregroundStyle(self.nativeSecondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                self.showsPreview.toggle()
            } label: {
                HStack(spacing: T.space4) {
                    Image(systemName: self.showsPreview ? "chevron.down" : "chevron.right")
                    Text(self.tr("ui.ai_advisor.preview_payload"))
                }
                .font(.app(size: T.FontSize.caption, weight: .medium))
            }
            .buttonStyle(.plain)
            if self.showsPreview {
                ScrollView {
                    Text(verbatim: self.previewText)
                        .font(.appMono(size: T.FontSize.micro))
                        .foregroundStyle(self.nativePrimaryLabel)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 150)
                .padding(T.space8)
                .background(
                    RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous)
                        .fill(self.nativeHoverFill.opacity(0.08)))
            }
        }
        .appSectionCard(padding: T.space10)
    }

    private func isPresetSelected(_ preset: AIAdvisorPreset) -> Bool {
        self.settings.providerProtocol == preset.providerProtocol
            && self.settings.trimmedBaseURL == preset.baseURL
            && self.settings.trimmedModel == preset.model
    }

    @MainActor
    private func resolvedProxyEndpoint(for settings: AIAdvisorSettings) async throws -> AIAdvisorProxyEndpoint? {
        guard settings.networkRoute == .activeProxy else { return nil }
        if self.appViewModel.isRemoteTarget {
            throw AIAdvisorError.activeProxyRemoteUnsupported
        }
        guard let endpoint = await self.resolveProxyEndpoint?() else {
            throw AIAdvisorError.activeProxyUnavailable
        }
        return endpoint
    }

    private func endpointDidChange() {
        self.workTask?.cancel()
        self.workTask = nil
        self.endpointGeneration = UUID()
        self.isFetchingModels = false
        self.isTesting = false
        self.models = []
        self.testResult = nil
        self.feedback = nil
        self.feedbackIsError = false
        self.reloadKeyForCurrentEndpoint()
    }

    private func reloadKeyForCurrentEndpoint() {
        self.apiKey = ""
        guard (try? self.settings.keychainAccount()) != nil else { return }
        self.apiKey = AIAdvisorSettings.loadStoredKey(for: self.settings, store: self.keyStore)
    }

    private func fetchModels() {
        guard !self.isBusy else { return }
        self.workTask?.cancel()
        self.feedback = nil
        self.testResult = nil
        self.isFetchingModels = true
        let draft = self.settings
        let key = self.apiKey.trimmed
        let generation = UUID()
        self.endpointGeneration = generation
        self.workTask = Task { @MainActor in
            defer {
                if self.endpointGeneration == generation {
                    self.isFetchingModels = false
                    self.workTask = nil
                }
            }
            do {
                try Task.checkCancellation()
                let endpoint = try await self.resolvedProxyEndpoint(for: draft)
                try Task.checkCancellation()
                let ids = try await self.service.fetchModels(
                    settings: draft,
                    apiKey: key,
                    route: draft.networkRoute,
                    proxyEndpoint: endpoint)
                guard !Task.isCancelled, self.endpointGeneration == generation else { return }
                self.models = ids
                self.feedback = self.tr("ui.ai_advisor.models_fetched", ids.count)
                self.feedbackIsError = false
            } catch is CancellationError {
                return
            } catch let error as AIAdvisorError {
                guard self.endpointGeneration == generation, error != .cancelled else { return }
                if error == .modelListUnsupported {
                    self.feedback = self.tr("ui.ai_advisor.models_unsupported")
                    self.feedbackIsError = false
                } else {
                    self.feedback = error.localizedMessage(language: self.language)
                    self.feedbackIsError = true
                }
            } catch {
                guard self.endpointGeneration == generation else { return }
                self.feedback = self.tr("ui.ai_advisor.error.unreachable")
                self.feedbackIsError = true
            }
        }
    }

    private func testConnection() {
        guard !self.isBusy else { return }
        self.workTask?.cancel()
        self.feedback = nil
        self.testResult = nil
        self.isTesting = true
        let draft = self.settings
        let key = self.apiKey.trimmed
        let generation = UUID()
        self.endpointGeneration = generation
        self.workTask = Task { @MainActor in
            defer {
                if self.endpointGeneration == generation {
                    self.isTesting = false
                    self.workTask = nil
                }
            }
            do {
                try Task.checkCancellation()
                let endpoint = try await self.resolvedProxyEndpoint(for: draft)
                try Task.checkCancellation()
                let result = try await self.service.testConnection(
                    settings: draft,
                    apiKey: key,
                    route: draft.networkRoute,
                    proxyEndpoint: endpoint)
                guard !Task.isCancelled, self.endpointGeneration == generation else { return }
                self.testResult = result
                self.feedback = self.tr("ui.ai_advisor.test_success", result.model, result.elapsedMs)
                self.feedbackIsError = false
            } catch is CancellationError {
                return
            } catch let error as AIAdvisorError {
                guard self.endpointGeneration == generation, error != .cancelled else { return }
                self.feedback = error.localizedMessage(language: self.language)
                self.feedbackIsError = true
            } catch {
                guard self.endpointGeneration == generation else { return }
                self.feedback = self.tr("ui.ai_advisor.error.unreachable")
                self.feedbackIsError = true
            }
        }
    }

    private func clearKey() {
        guard let account = try? self.settings.keychainAccount() else {
            self.feedback = AIAdvisorError.invalidBaseURL.localizedMessage(language: self.language)
            self.feedbackIsError = true
            return
        }
        do {
            try self.keyStore.delete(account: account)
            AIAdvisorSettings.setStoredKeyAccount(account, hasKey: false, in: self.defaults)
            self.apiKey = ""
            self.feedback = self.tr("ui.ai_advisor.key_cleared")
            self.feedbackIsError = false
            self.onSaved?()
        } catch {
            self.feedback = self.tr("ui.ai_advisor.error.keychain")
            self.feedbackIsError = true
        }
    }

    private func save() {
        do {
            try AIAdvisorService.validateChatCredentials(settings: self.settings, apiKey: self.apiKey)
        } catch let error as AIAdvisorError {
            self.feedback = error.localizedMessage(language: self.language)
            self.feedbackIsError = true
            return
        } catch {
            self.feedback = AIAdvisorError.invalidBaseURL.localizedMessage(language: self.language)
            self.feedbackIsError = true
            return
        }
        guard let account = try? self.settings.keychainAccount() else {
            self.feedback = AIAdvisorError.invalidBaseURL.localizedMessage(language: self.language)
            self.feedbackIsError = true
            return
        }
        do {
            try self.keyStore.save(self.apiKey.trimmed, account: account)
            AIAdvisorSettings.setStoredKeyAccount(account, hasKey: !self.apiKey.trimmed.isEmpty, in: self.defaults)
        } catch {
            self.feedback = self.tr("ui.ai_advisor.error.keychain")
            self.feedbackIsError = true
            return
        }
        self.settings.save(to: self.defaults)
        self.onSaved?()
        self.dismiss()
    }
}
