import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct BatchIPQualityDetailView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel

    let item: BatchIPQualityNodeItem
    let sharedIPCount: Int
    let targetChecks: [BatchAIUnlockTarget: NodeTargetCheckRecord]
    let inspection: NodeDeepInspectionReport?
    let routeVerification: PostSwitchRouteVerification?
    let aiRankingItem: AIAdvisorRankingItem?
    let isCurrentSelection: Bool
    let canSwitch: Bool
    let switchBusy: Bool
    let isSwitching: Bool
    let canRunProbes: Bool
    let canVerifyRoute: Bool
    let canCopySummary: Bool
    let isSamplingStability: Bool
    let isVerifyingRoute: Bool
    let onSwitch: () -> Void
    let onRunStability: () -> Void
    let onVerifyRoute: (BatchAIUnlockTarget) -> Void
    let onCopySummary: (String) -> Void

    private var report: NodeIPQualityReport? {
        self.item.status.report
    }

    var body: some View {
        VStack(alignment: .leading, spacing: T.space10) {
            self.exitSection
            Divider().opacity(0.3)
            self.profileSection
            Divider().opacity(0.3)
            self.unlockSection
            if let ranking = self.aiRankingItem, !ranking.highlights.isEmpty || !ranking.cautions.isEmpty {
                Divider().opacity(0.3)
                self.aiSection(ranking)
            }
            Divider().opacity(0.3)
            self.actionRow
            if let routeVerification = self.routeVerification {
                self.routeVerificationNote(routeVerification)
            }
        }
        .padding(T.space10)
        .background(
            RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous)
                .fill(self.nativeHoverFill.opacity(0.06)))
        .overlay(
            RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.16), lineWidth: 1))
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.app(size: T.FontSize.caption, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private var exitSection: some View {
        VStack(alignment: .leading, spacing: T.space4) {
            self.sectionTitle(self.tr("ui.ip_quality.detail.exit"))
            self.factRow("IPv4", value: self.ipv4Value, monospaced: true)
            self.factRow("IPv6", value: self.ipv6Value, monospaced: true)
            if let alternate = self.report?.alternateEgressIP {
                self.factRow(
                    self.tr("ui.batch_ip_quality.split_egress"),
                    value: alternate,
                    monospaced: true,
                    tint: self.nativeInfo)
            }
            self.factRow(self.tr("ui.ip_quality.detail.location"), value: self.report?.locationSummary ?? self.noData, monospaced: false)
            self.factRow(self.tr("ui.ip_quality.detail.asn"), value: self.asnValue, monospaced: false)
            self.factRow(self.tr("ui.ip_quality.detail.announced_prefix"), value: self.announcedPrefixValue, monospaced: true)
            self.factRow(self.tr("ui.ip_quality.detail.rir_country"), value: self.rirCountryValue, monospaced: false)
            self.factRow(self.tr("ui.ip_quality.detail.ptr"), value: self.inspection?.ptrHostname ?? self.noData, monospaced: true)
            if let dual = self.inspection?.dualStack, dual.hasBothStacks {
                self.factRow(self.tr("ui.ip_quality.detail.dual_stack"), value: self.dualStackValue(dual), monospaced: false)
            }
            if let stability = self.inspection?.stability {
                self.factRow(self.tr("ui.ip_quality.detail.stability"), value: self.stabilityValue(stability), monospaced: false)
            }
        }
    }

    private var profileSection: some View {
        VStack(alignment: .leading, spacing: T.space4) {
            self.sectionTitle(self.tr("ui.ip_quality.detail.profile"))
            self.factRow(
                self.tr("ui.ip_quality.detail.risk_score"),
                value: self.riskScoreValue,
                monospaced: false,
                tint: self.riskScoreTint)
            self.factRow(
                self.tr("ui.ip_quality.detail.type_label"),
                value: self.typeValue,
                monospaced: false,
                tint: self.inspection?.hasTypeConflict == true ? self.nativeWarning : self.nativePrimaryLabel)
            self.factRow(self.tr("ui.ip_quality.detail.origin"), value: self.originValue, monospaced: false)
            self.factRow(
                self.tr("ui.ip_quality.detail.risk_flags"),
                value: self.riskFlagsValue,
                monospaced: false,
                tint: (self.report?.significantRiskFlags.isEmpty == false) ? self.nativeWarning : self.nativePrimaryLabel)
            self.factRow(
                self.tr("ui.ip_quality.detail.shared_exit"),
                value: self.sharedExitValue,
                monospaced: false,
                tint: self.sharedIPCount > 1 ? self.nativeWarning : self.nativePrimaryLabel)
            if let report = self.report, report.isDegraded {
                self.factRow(
                    self.tr("ui.ip_quality.detail.fallback"),
                    value: self.fallbackValue(report),
                    monospaced: false,
                    tint: self.nativeWarning)
            }
        }
    }

    private var unlockSection: some View {
        VStack(alignment: .leading, spacing: T.space6) {
            self.sectionTitle(self.tr("ui.ip_quality.detail.unlock"))
            ForEach(BatchAIUnlockTarget.allCases) { target in
                self.unlockRow(target)
            }
        }
    }

    private func unlockRow(_ target: BatchAIUnlockTarget) -> some View {
        let record = self.targetChecks[target]
        let statusText: String
        let statusTint: Color
        if let record {
            statusText = self.targetResultText(record)
            if record.isUnlocked {
                statusTint = self.nativePositive
            } else if record.isGoogleCN {
                statusTint = self.nativeCritical
            } else {
                statusTint = BatchIPQualityPresentation.tint(for: BatchIPQualityPresentation.statusKind(for: record.result))
            }
        } else {
            statusText = self.item.status == .checking
                ? self.tr("ui.batch_unlock.status.checking")
                : self.tr("ui.ip_quality.status.not_tested")
            statusTint = self.nativeTertiaryLabel
        }
        let regionText = record.map(self.targetRegionText) ?? self.noData
        let observedText = record.map { $0.observedIP ?? self.tr("ui.ip_quality.detail.unobserved") }
            ?? (record == nil ? self.noData : self.tr("ui.ip_quality.detail.unobserved"))
        let differs = self.observedEgressDiffers(record)
        return VStack(alignment: .leading, spacing: T.space2) {
            HStack(spacing: T.space6) {
                Text(verbatim: target.displayName)
                    .font(.app(size: T.FontSize.caption, weight: .medium))
                    .foregroundStyle(self.nativePrimaryLabel)
                    .lineLimit(1)
                    .fixedSize()
                Text(verbatim: statusText)
                    .font(.app(size: T.FontSize.caption, weight: .medium))
                    .foregroundStyle(statusTint)
                    .lineLimit(1)
                    .minimumScaleFactor(T.minimumScale)
                Spacer(minLength: 0)
                if differs {
                    SemanticTag(
                        text: self.tr("ui.batch_ip_quality.split_egress"),
                        tint: self.nativeWarning,
                        monospaced: false)
                }
            }
            HStack(spacing: T.space6) {
                Text(verbatim: self.tr("ui.ip_quality.detail.region", regionText))
                Text(verbatim: "·")
                    .foregroundStyle(self.nativeTertiaryLabel)
                Text(verbatim: self.tr("ui.ip_quality.detail.observed_egress", observedText))
                    .foregroundStyle(differs ? self.nativeWarning : self.nativeSecondaryLabel)
            }
            .font(.app(size: T.FontSize.caption))
            .foregroundStyle(self.nativeSecondaryLabel)
            .lineLimit(1)
            .truncationMode(.middle)
        }
    }

    private func aiSection(_ ranking: AIAdvisorRankingItem) -> some View {
        VStack(alignment: .leading, spacing: T.space4) {
            self.sectionTitle(self.tr("ui.ip_quality.detail.ai"))
            ForEach(Array(ranking.highlights.enumerated()), id: \.offset) { _, highlight in
                HStack(alignment: .top, spacing: T.space6) {
                    Text(verbatim: "✓")
                        .font(.app(size: T.FontSize.caption, weight: .semibold))
                        .foregroundStyle(self.nativePositive)
                    Text(verbatim: highlight)
                        .font(.app(size: T.FontSize.caption))
                        .foregroundStyle(self.nativePrimaryLabel)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(Array(ranking.cautions.enumerated()), id: \.offset) { _, caution in
                HStack(alignment: .top, spacing: T.space6) {
                    Text(verbatim: "⚠")
                        .font(.app(size: T.FontSize.caption, weight: .semibold))
                        .foregroundStyle(self.nativeWarning)
                    Text(verbatim: caution)
                        .font(.app(size: T.FontSize.caption))
                        .foregroundStyle(self.nativePrimaryLabel)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var actionRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: T.space6) {
                if self.isCurrentSelection {
                    SemanticTag(
                        text: self.tr("ui.batch_unlock.in_use"),
                        tint: self.nativeAccent,
                        monospaced: false)
                } else {
                    Button {
                        self.onSwitch()
                    } label: {
                        if self.isSwitching {
                            HStack(spacing: T.space4) {
                                ProgressView().controlSize(.mini)
                                Text(self.tr("ui.batch_unlock.use_node"))
                            }
                        } else {
                            Text(self.tr("ui.batch_unlock.use_node"))
                        }
                    }
                    .appBorderedButtonStyle()
                    .controlSize(.small)
                    .disabled(!self.canSwitch || self.switchBusy)
                    .help(self.canSwitch
                        ? self.tr("ui.batch_unlock.use_node")
                        : self.tr("ui.ai_advisor.not_eligible_help"))
                }

                Button {
                    self.onRunStability()
                } label: {
                    if self.isSamplingStability {
                        HStack(spacing: T.space4) {
                            ProgressView().controlSize(.mini)
                            Text(self.tr("ui.batch_ip_quality.detail.sampling"))
                        }
                    } else {
                        Label(self.tr("ui.ip_quality.action.stability"), systemImage: "waveform.path.ecg")
                    }
                }
                .appBorderedButtonStyle()
                .controlSize(.small)
                .disabled(!self.canRunProbes || self.isSamplingStability)

                if self.canVerifyRoute || self.isVerifyingRoute {
                    Menu {
                        ForEach(BatchAIUnlockTarget.allCases) { target in
                            Button(target.verificationDomain) {
                                self.onVerifyRoute(target)
                            }
                        }
                    } label: {
                        if self.isVerifyingRoute {
                            HStack(spacing: T.space4) {
                                ProgressView().controlSize(.mini)
                                Text(self.tr("ui.batch_ip_quality.detail.verifying_route"))
                            }
                        } else {
                            Label(self.tr("ui.batch_ip_quality.detail.verify_route"), systemImage: "arrow.triangle.branch")
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .disabled(self.isVerifyingRoute)
                }

                if self.canCopySummary, let summary = self.summaryText {
                    Button {
                        self.onCopySummary(summary)
                    } label: {
                        Label(self.tr("ui.batch_ip_quality.detail.copy_summary"), systemImage: "doc.on.doc")
                    }
                    .appBorderedButtonStyle()
                    .controlSize(.small)
                }
            }
        }
    }

    private func routeVerificationNote(_ verification: PostSwitchRouteVerification) -> some View {
        let timeText = verification.verifiedAt.formatted(date: .omitted, time: .shortened)
        return Group {
            switch (verification.verdict, verification.outcome) {
            case let (.matchedSelectedNode, .matched(result)):
                let chain = result.chain.joined(separator: " → ")
                let rule = [result.canonicalRuleType, result.rulePayload].compactMap { $0 }.joined(separator: ",")
                SheetNote(
                    text: self.tr("ui.batch_ip_quality.detail.route_matched", verification.domain, chain, rule.isEmpty ? result.policy : rule, timeText),
                    tint: self.nativePositive,
                    symbol: "checkmark.seal")
            case let (.matchedWithDialError(dialError), .matched(result)):
                let chain = result.chain.joined(separator: " → ")
                SheetNote(
                    text: self.tr("ui.batch_ip_quality.detail.route_dial_error", verification.domain, chain, dialError),
                    tint: self.nativeWarning,
                    symbol: "exclamationmark.triangle")
            case let (.routedElsewhere, .matched(result)):
                let chain = result.chain.joined(separator: " → ")
                let rule = [result.canonicalRuleType, result.rulePayload].compactMap { $0 }.joined(separator: ",")
                SheetNote(
                    text: self.tr("ui.batch_ip_quality.detail.route_mismatch", verification.domain, chain, rule.isEmpty ? result.policy : rule, timeText),
                    tint: self.nativeWarning,
                    symbol: "exclamationmark.triangle")
            default:
                SheetNote(
                    text: self.tr("ui.batch_ip_quality.detail.route_unconfirmed", verification.domain, timeText),
                    tint: self.nativeWarning,
                    symbol: "questionmark.circle")
            }
        }
    }

    private var noData: String {
        self.tr("ui.ip_quality.detail.no_data")
    }

    private var ipv4Value: String {
        if let report = self.report {
            if let v4 = report.ipv4 { return v4 }
            return BatchIPQualityProbe.validIPv4(report.primaryIP) ? report.primaryIP : self.noData
        }
        if case let .failed(_, detectedIP, _, _) = self.item.status {
            return detectedIP ?? self.noData
        }
        return self.noData
    }

    private var ipv6Value: String {
        if let report = self.report {
            if let v6 = report.ipv6 { return v6 }
            return BatchIPQualityProbe.validIPv6(report.primaryIP) ? report.primaryIP : self.noData
        }
        if case let .failed(_, _, ipv6, _) = self.item.status {
            return ipv6 ?? self.noData
        }
        return self.noData
    }

    private var asnValue: String {
        guard let report = self.report else { return self.noData }
        let parts = [report.asnNumber, report.asnOrg].compactMap { $0?.trimmedNonEmpty }
        return parts.isEmpty ? self.noData : parts.joined(separator: " · ")
    }

    private var announcedPrefixValue: String {
        guard let ripe = self.inspection?.ripestat else { return self.noData }
        let parts = [
            ripe.announcedPrefix,
            ripe.originASNs.isEmpty ? nil : ripe.originASNs.joined(separator: ", "),
        ].compactMap { $0?.trimmedNonEmpty }
        return parts.isEmpty ? self.noData : parts.joined(separator: " · ")
    }

    private var rirCountryValue: String {
        guard let ripe = self.inspection?.ripestat, let country = ripe.rirCountry else { return self.noData }
        return ripe.rir.map { "\($0) · \(country)" } ?? country
    }

    private func dualStackValue(_ dual: DualStackComparison) -> String {
        let v4 = [dual.ipv4Country, dual.ipv4ASN, dual.ipv4Type == .unknown ? nil : self.tr("ui.ip_quality.type." + dual.ipv4Type.rawValue)]
            .compactMap { $0 }.joined(separator: " ")
        let v6 = [dual.ipv6Country, dual.ipv6ASN, dual.ipv6Type == .unknown ? nil : self.tr("ui.ip_quality.type." + dual.ipv6Type.rawValue)]
            .compactMap { $0 }.joined(separator: " ")
        let verdict: String = switch dual.verdict {
        case .consistent: self.tr("ui.batch_ip_quality.detail.dual_consistent")
        case .mismatch: self.tr("ui.batch_ip_quality.detail.dual_mismatch")
        case .insufficientEvidence: self.tr("ui.batch_ip_quality.detail.dual_insufficient")
        }
        return "IPv4 \(v4.isEmpty ? self.noData : v4) · IPv6 \(v6.isEmpty ? self.noData : v6) · \(verdict)"
    }

    private func stabilityValue(_ stability: ExitStabilityReport) -> String {
        let verdict: String = switch stability.verdict {
        case .stable: self.tr("ui.batch_ip_quality.detail.stability_stable")
        case .changed: self.tr("ui.batch_ip_quality.detail.stability_changed", stability.uniqueIPv4s.count, stability.uniqueIPv6s.count)
        case .insufficientEvidence: self.tr("ui.batch_ip_quality.detail.stability_insufficient")
        }
        return self.tr("ui.batch_ip_quality.detail.stability", stability.validSampleCount, stability.samples.count) + " · " + verdict
    }

    private var riskScoreValue: String {
        guard let report = self.report else { return self.noData }
        guard let score = report.fraudScore else { return self.tr("ui.ai_advisor.fact.no_score") }
        let source = report.actualScoreSource?.displayName ?? report.source.displayName
        let family = report.actualScoreFamily?.displayName ?? self.noData
        return self.tr("ui.ip_quality.detail.risk_score_value", score, source, family)
    }

    private var riskScoreTint: Color {
        guard let score = self.report?.fraudScore else { return self.nativeSecondaryLabel }
        return BatchIPQualityPresentation.scoreTint(for: score)
    }

    private var typeValue: String {
        guard let report = self.report, report.ipType != .unknown else { return self.noData }
        let typeName = self.tr("ui.egress.type." + report.ipType.rawValue)
        guard self.inspection != nil else { return typeName }
        let conflictText = self.inspection?.hasTypeConflict == true
            ? self.tr("ui.ip_quality.detail.type_conflict")
            : self.tr("ui.ip_quality.detail.type_consistent")
        return "\(typeName) · \(conflictText)"
    }

    private var originValue: String {
        guard let report = self.report else { return self.noData }
        switch report.ipOrigin {
        case let .native(country):
            return self.tr("ui.egress.native", country)
        case let .broadcast(asn, location):
            if let asn, let location {
                return self.tr("ui.egress.broadcast", asn, location)
            }
            if let location {
                return self.tr("ui.egress.broadcast_code", location)
            }
            return self.tr("ui.egress.broadcast_plain")
        case .unknown:
            return self.noData
        }
    }

    private var riskFlagsValue: String {
        guard let report = self.report else { return self.noData }
        let flags = report.riskFlags.map { self.tr("ui.egress.flag." + $0.rawValue) }.joined(separator: ", ")
        switch report.riskFlagCoverage {
        case .complete:
            return flags.isEmpty ? self.tr("ui.batch_ip_quality.flags_clean") : flags
        case .partial:
            if flags.isEmpty {
                return self.tr("ui.batch_ip_quality.flags_partial")
            }
            return "\(flags) (\(self.tr("ui.batch_ip_quality.flags_partial")))"
        case .unchecked:
            return self.tr("ui.batch_ip_quality.flags_unchecked")
        }
    }

    private var sharedExitValue: String {
        guard self.sharedIPCount > 1 else {
            return self.tr("ui.ip_quality.detail.shared_exit_single")
        }
        return self.tr("ui.batch_ip_quality.shared_ip", self.sharedIPCount)
            + " · " + self.tr("ui.batch_ip_quality.shared_ip_hint", self.sharedIPCount)
    }

    private func fallbackValue(_ report: NodeIPQualityReport) -> String {
        let reason: String
        if let failure = report.fallbackReason {
            reason = self.tr(failure.titleKey)
        } else if report.alternateEgressIP != nil {
            reason = self.tr("ui.batch_ip_quality.split_egress")
        } else {
            reason = self.tr("ui.common.unknown")
        }
        return self.tr("ui.ip_quality.detail.fallback_value", reason, report.source.displayName)
    }

    private func observedEgressDiffers(_ record: NodeTargetCheckRecord?) -> Bool {
        guard let observed = record?.observedIP,
              let primary = self.report?.primaryIP,
              let observedCanonical = BatchIPQualityProbe.canonicalIP(observed),
              let primaryCanonical = BatchIPQualityProbe.canonicalIP(primary)
        else { return false }
        return observedCanonical != primaryCanonical
    }

    private func targetRegionText(_ record: NodeTargetCheckRecord) -> String {
        if let google = record.googleLocation, case let .regionSupported(code) = google {
            return code
        }
        if case let .regionSupported(code) = record.result {
            return code
        }
        if case let .regionRestricted(code) = record.result, let code {
            return code
        }
        return self.noData
    }

    private func targetResultText(_ record: NodeTargetCheckRecord) -> String {
        if record.isGoogleCN {
            return self.tr("ui.batch_unlock.google_cn")
        }
        switch record.result {
        case let .regionSupported(code):
            if let google = record.googleLocation, case let .regionSupported(gCode) = google {
                return "\(code) · Google \(gCode)"
            }
            return self.tr("ui.sites.supported", code)
        case let .regionRestricted(code):
            return code.map { self.tr("ui.sites.restricted_region", $0) } ?? self.tr("ui.sites.restricted")
        case let .unconfirmed(issue):
            return issue.title(language: self.language)
        case .indeterminate:
            return self.tr("ui.sites.indeterminate")
        case .timeout:
            return self.tr("ui.common.timeout")
        case .unreachable, .proxyUnavailable, .proxyAuthRequired, .controllerError:
            return self.tr("ui.sites.unreachable")
        case let .reachable(ms):
            return self.tr("ui.common.latency_ms", ms)
        }
    }

    private var summaryText: String? {
        if let inspection = self.inspection {
            return inspection.redactedSummary(
                targetChecks: self.targetChecks,
                routeVerification: self.routeVerification)
        }
        guard let report = self.report else { return nil }
        let minimal = NodeDeepInspectionReport(
            nodeName: self.item.nodeName,
            inspectedAt: Date(),
            primaryIPv4: report.ipv4,
            primaryIPv6: report.ipv6,
            alternateEgressIP: report.alternateEgressIP,
            providerEvidences: [
                ProviderEvidenceItem(
                    sourceName: report.source.displayName,
                    observedIP: report.primaryIP,
                    countryCode: report.countryCode,
                    ipType: report.ipType,
                    scoreText: report.fraudScore.map { "\($0)/100" },
                    ipOrigin: report.ipOrigin,
                    riskFlags: report.riskFlags,
                    riskFlagCoverage: report.riskFlagCoverage,
                    asnNumber: report.asnNumber,
                    asnOrg: report.asnOrg,
                    isSplitFromReference: report.alternateEgressIP != nil),
            ],
            hasTypeConflict: false,
            hasGeoProviderConflict: false,
            rirBroadcastCountryMismatch: nil,
            ripestat: nil,
            ptrHostname: nil,
            dualStack: nil,
            stability: nil)
        return minimal.redactedSummary(
            targetChecks: self.targetChecks,
            routeVerification: self.routeVerification)
    }

    private func factRow(_ label: String, value: String, monospaced: Bool, tint: Color = .primary) -> some View {
        HStack(alignment: .top, spacing: T.space8) {
            Text(verbatim: label)
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: T.space8)
            Text(verbatim: value)
                .font(monospaced ? .appMono(size: T.FontSize.caption) : .app(size: T.FontSize.caption))
                .foregroundStyle(tint)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}
