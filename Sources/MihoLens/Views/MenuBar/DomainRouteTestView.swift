import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct DomainRouteTestView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    let context: DomainRouteContext

    @State private var batch = false
    @State private var domainInput: String
    @State private var runToken: UUID?
    @State private var startedToken: UUID?
    @State private var isTesting = false
    @State private var result: DomainRouteResult?
    @State private var errorKey: String?
    @State private var recentQueries: [String] = []
    @FocusState private var isInputFocused: Bool

    init(context: DomainRouteContext) {
        self.context = context
        self._domainInput = State(initialValue: context.initialDomain)
    }

    private var subtitle: String {
        if self.appViewModel.isRemoteTarget {
            return self.tr("ui.native_rule.runtime_source")
        }
        return self.appViewModel.selectedConfigName
    }

    private var isCoreAvailable: Bool {
        self.appViewModel.isRemoteTarget || self.appViewModel.processManager.isRunning
    }

    var body: some View {
        if batch {
            RouteChecklistView(checklist: appViewModel.controllerSession.routeChecklist,
                               session: context.session, available: isCoreAvailable) { batch = false }
        } else {
            singleTest
        }
    }

    private var singleTest: some View {
        ModalSheetContainer(
            title: self.tr("ui.domain_route.title"),
            subtitle: self.subtitle,
            symbol: "signpost.right",
            width: 460)
        {
            VStack(alignment: .leading, spacing: T.space12) {
                self.inputCard

                if !self.isCoreAvailable {
                    SheetNote(
                        text: self.tr("ui.domain_route.error.core_stopped"),
                        tint: self.nativeWarning,
                        symbol: "exclamationmark.triangle")
                } else if !self.appViewModel.isRemoteTarget && !self.appViewModel.nativeRulesMatchRuntime {
                    SheetNote(
                        text: self.tr("ui.domain_route.runtime_diff_hint"),
                        tint: self.nativeWarning)
                }

                if self.isTesting {
                    HStack(spacing: T.space8) {
                        ProgressView().controlSize(.small)
                        Text(self.tr("ui.domain_route.testing"))
                            .font(.app(size: T.FontSize.callout))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .appSectionCard(padding: 12)
                }

                if let errorKey {
                    SheetNote(
                        text: self.tr(errorKey),
                        tint: self.nativeCritical,
                        symbol: "exclamationmark.triangle")
                }

                if let result {
                    self.resultCard(result)
                }

                SheetNote(text: self.tr("ui.domain_route.note"))
            }
        } footer: {
            HStack(spacing: T.space8) {
                Button(self.tr("ui.domain_route.test")) {
                    self.triggerTest()
                }
                .appBorderedButtonStyle(prominent: true)
                .disabled(self.domainInput.trimmed.isEmpty || self.isTesting || !self.isCoreAvailable)
                if self.isTesting { ProgressView().controlSize(.small) }
                Button(tr("ui.routes.batch")) { batch = true }
                    .appBorderedButtonStyle().disabled(isTesting)
                Spacer()
                Button(self.tr("ui.action.close")) { self.dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .appBorderedButtonStyle()
            }
        }
        .onAppear {
            self.isInputFocused = true
            if self.runToken == nil, !self.domainInput.trimmed.isEmpty, self.isCoreAvailable {
                self.triggerTest()
            }
        }
        .task(id: self.runToken) {
            guard let runToken, runToken != startedToken else { return }
            startedToken = runToken
            let raw = self.domainInput.trimmed
            self.isTesting = true
            self.errorKey = nil
            defer { self.isTesting = false }

            let outcome = await self.appViewModel.testDomainRoute(raw)
            guard !Task.isCancelled else { return }
            switch outcome {
            case let .matched(matched):
                self.result = matched
                self.recordHistory(matched.query.host)
            case .invalidDomain:
                self.result = nil
                self.errorKey = "ui.domain_route.error.invalid"
            case .controllerError:
                self.result = nil
                self.errorKey = self.isCoreAvailable
                    ? "ui.domain_route.error.controller"
                    : "ui.domain_route.error.core_stopped"
            case .proxyUnavailable:
                self.result = nil
                self.errorKey = "ui.domain_route.error.proxy_unavailable"
            case .proxyAuthRequired:
                self.result = nil
                self.errorKey = "ui.domain_route.error.proxy_auth"
            case .timeout:
                self.result = nil
                self.errorKey = "ui.domain_route.error.timeout"
            }
        }
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: T.space8) {
            Text(self.tr("ui.domain_route.input_label"))
                .font(.app(size: T.FontSize.caption, weight: .semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: T.space6) {
                TextField(self.tr("ui.domain_route.placeholder"), text: self.$domainInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.appMono(size: T.FontSize.callout))
                    .focused(self.$isInputFocused)
                    .onSubmit { self.triggerTest() }
                if !self.domainInput.isEmpty {
                    Button {
                        self.domainInput = ""
                        self.errorKey = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(self.tr("ui.action.clear_search"))
                    .accessibilityLabel(self.tr("ui.action.clear_search"))
                }
            }
            if !self.recentQueries.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: T.space4) {
                        ForEach(self.recentQueries, id: \.self) { host in
                            Button {
                                self.domainInput = host
                                self.triggerTest()
                            } label: {
                                Text(verbatim: host)
                                    .font(.appMono(size: T.FontSize.caption))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(self.nativeControlFill.opacity(0.65), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(self.isTesting)
                        }
                    }
                }
            }
        }
        .appSectionCard(padding: 12)
    }

    @ViewBuilder
    private func resultCard(_ result: DomainRouteResult) -> some View {
        let candidates = self.appViewModel.domainRouteRuleCandidates(result)
        let finalTint = self.policyTint(result.finalNode)

        VStack(alignment: .leading, spacing: T.space10) {
            HStack(spacing: T.space8) {
                Text(verbatim: result.query.target)
                    .font(.appMono(size: T.FontSize.body, weight: .semibold))
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                SemanticTag(
                    text: self.tr(self.modeTitleKey(result.mode)),
                    tint: self.nativeInfo,
                    monospaced: false)
            }

            Divider().opacity(0.45)

            // Matched rule
            self.detailRow(label: self.tr("ui.domain_route.matched_rule")) {
                if let ruleType = result.canonicalRuleType {
                    HStack(spacing: T.space6) {
                        SemanticTag(text: ruleType, tint: self.nativeAccent, monospaced: true)
                        if let payload = result.rulePayload?.trimmedNonEmpty {
                            Text(verbatim: payload)
                                .font(.appMono(size: T.FontSize.callout))
                                .textSelection(.enabled)
                                .lineLimit(2)
                        }
                    }
                } else {
                    Text(self.tr(result.mode == .direct
                        ? "ui.domain_route.mode_bypass_direct"
                        : "ui.domain_route.mode_bypass_global"))
                        .font(.app(size: T.FontSize.callout))
                        .foregroundStyle(.secondary)
                }
            }

            // Policy chain
            self.detailRow(label: self.tr("ui.domain_route.policy_chain")) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: T.space4) {
                        ForEach(Array(result.chain.enumerated()), id: \.offset) { index, hop in
                            if index > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            let isFinal = index == result.chain.count - 1
                            SemanticTag(
                                text: hop,
                                tint: isFinal ? finalTint : self.nativeSecondaryLabel,
                                monospaced: false)
                        }
                    }
                }
            }

            // Final exit node
            self.detailRow(label: self.tr("ui.domain_route.final_node")) {
                HStack(spacing: T.space6) {
                    Text(verbatim: result.finalNode)
                        .font(.app(size: T.FontSize.body, weight: .semibold))
                        .foregroundStyle(finalTint)
                        .textSelection(.enabled)
                        .lineLimit(2)
                    if let nodeType = result.finalNodeType {
                        SemanticTag(text: nodeType, tint: self.nativeSecondaryLabel, monospaced: true)
                    }
                }
            }

            if let dialError = result.dialError {
                SheetNote(
                    text: self.tr("ui.domain_route.dial_error_hint", dialError),
                    tint: self.nativeWarning)
            }

            if !candidates.isEmpty || self.appViewModel.canEditQuickRules {
                Divider().opacity(0.45)
                HStack(spacing: T.space8) {
                    if !candidates.isEmpty {
                        Button {
                            self.appViewModel.navigateToDomainRouteRules(result)
                        } label: {
                            Label(self.tr("ui.domain_route.locate_rule"), systemImage: "scope")
                        }
                        .appBorderedButtonStyle()
                        .controlSize(.small)
                    }
                    if self.appViewModel.canEditQuickRules {
                        Button {
                            self.appViewModel.requestDomainRouteOverride(result)
                        } label: {
                            Label(self.tr("ui.domain_route.add_override"), systemImage: "plus")
                        }
                        .appBorderedButtonStyle()
                        .controlSize(.small)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .appSectionCard(padding: 12)
    }

    private func detailRow<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func triggerTest() {
        guard !self.domainInput.trimmed.isEmpty, !self.isTesting, self.isCoreAvailable else { return }
        self.errorKey = nil
        self.runToken = UUID()
    }

    private func recordHistory(_ host: String) {
        self.recentQueries.removeAll { $0.caseInsensitiveCompare(host) == .orderedSame }
        self.recentQueries.insert(host, at: 0)
        if self.recentQueries.count > 6 {
            self.recentQueries.removeLast(self.recentQueries.count - 6)
        }
    }

    private func modeTitleKey(_ mode: CoreMode) -> String {
        switch mode {
        case .rule: "ui.mode.rule"
        case .global: "ui.mode.global"
        case .direct: "ui.mode.direct"
        }
    }

    private func policyTint(_ node: String) -> Color {
        switch node.uppercased() {
        case "DIRECT": self.nativePositive
        case "REJECT", "REJECT-DROP": self.nativeCritical
        default: self.nativeInfo
        }
    }
}
