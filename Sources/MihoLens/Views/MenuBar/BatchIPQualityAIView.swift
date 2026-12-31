import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

enum AIAdvisorPhase: Equatable {
    case idle
    case packaging
    case requesting(startedAt: Date)
    case parsing

    var isIdle: Bool {
        self == .idle
    }
}

struct AIAdvisorChip: View {
    let text: String
    var tint: Color = .secondary

    var body: some View {
        Text(verbatim: self.text)
            .font(.app(size: T.FontSize.caption, weight: .medium))
            .foregroundStyle(self.tint)
            .lineLimit(1)
            .minimumScaleFactor(T.minimumScale)
            .padding(.horizontal, T.space6)
            .padding(.vertical, T.space2)
            .background(self.tint.opacity(0.10), in: Capsule(style: .continuous))
    }
}

struct BatchIPQualityReportCard: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel

    let report: AIAdvisorReport?
    let phase: AIAdvisorPhase
    let error: AIAdvisorError?
    let aiConfigured: Bool
    let settings: AIAdvisorSettings
    let isStale: Bool
    let detectedAt: Date?
    let validNodeCount: Int
    let destinations: [BatchUnlockDestination]
    @Binding var destinationID: String?
    let destinationCurrent: String?
    let eligibleNodes: Set<String>
    let switchingNode: String?
    let isBusy: Bool
    let nodeReports: [String: NodeIPQualityReport]
    let sharedIPCounts: [String: Int]
    let targetChecksByNode: [String: [BatchAIUnlockTarget: NodeTargetCheckRecord]]
    let onRegenerate: () -> Void
    let onCopyReport: () -> Void
    let onViewPayload: () -> Void
    let onConfigureAI: () -> Void
    let onStop: () -> Void
    let onRetry: () -> Void
    let onSwitchNode: (String) -> Void
    let onSwitchProxyAndRetry: () -> Void

    @State private var summaryExpanded = false
    @State private var showsAllRecommended = false
    @State private var showsCandidates = false
    @State private var showsAvoid = false

    private var headerTitle: String {
        if self.report != nil {
            return self.tr("ui.ip_quality.report.title")
        }
        if !self.aiConfigured {
            return self.tr("ui.ip_quality.report.unconfigured_title")
        }
        return self.tr("ui.ip_quality.report.title")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: T.space10) {
            self.headerRow
            if let detectedAt = self.detectedAt {
                self.detectionTimeRow(detectedAt)
            }
            if self.phase != .idle {
                self.generatingBody
            } else if let error = self.error {
                self.errorBody(error)
            } else if let report = self.report {
                if report.isFallback {
                    self.fallbackBody(report)
                } else {
                    self.reportBody(report)
                }
            } else if !self.aiConfigured {
                self.unconfiguredBody
            } else {
                self.readyBody
            }
        }
        .appSectionCard(padding: T.space12)
    }

    private var headerRow: some View {
        HStack(spacing: T.space6) {
            Image(systemName: "sparkles")
                .font(.app(size: T.FontSize.caption, weight: .semibold))
                .foregroundStyle(self.nativePurple)
            Text(self.headerTitle)
                .font(.app(size: T.FontSize.subheadline, weight: .semibold))
                .foregroundStyle(self.nativePrimaryLabel)
                .lineLimit(1)
            if let report = self.report {
                Text(verbatim: self.tr(
                    "ui.ip_quality.report.model_time",
                    report.model,
                    report.createdAt.formatted(date: .omitted, time: .shortened)))
                    .font(.appMono(size: T.FontSize.caption))
                    .foregroundStyle(self.nativeSecondaryLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if self.isStale {
                    SemanticTag(
                        text: self.tr("ui.ip_quality.report.stale"),
                        tint: self.nativeWarning,
                        monospaced: false)
                }
            }
            Spacer(minLength: 0)
            if !self.destinations.isEmpty {
                self.destinationPicker
            }
            if self.report != nil {
                self.moreMenu
            }
        }
    }

    private func detectionTimeRow(_ date: Date) -> some View {
        HStack(spacing: T.space4) {
            Image(systemName: "clock")
                .font(.app(size: T.FontSize.micro, weight: .medium))
            Text(verbatim: self.tr(
                "ui.batch_ip_quality.batch_time",
                date.formatted(date: .numeric, time: .shortened)))
                .font(.app(size: T.FontSize.caption))
        }
        .foregroundStyle(self.nativeSecondaryLabel)
    }

    private var destinationPicker: some View {
        HStack(spacing: T.space4) {
            Text(self.tr("ui.batch_unlock.destination"))
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
            Picker("", selection: self.$destinationID) {
                Text(self.tr("ui.batch_unlock.choose_destination")).tag(nil as String?)
                ForEach(self.destinations) { choice in
                    Text(verbatim: choice.id).tag(Optional(choice.id))
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 120)
            .disabled(self.isBusy || self.switchingNode != nil)
        }
        .layoutPriority(1)
    }

    private var moreMenu: some View {
        Menu {
            Button(self.tr("ui.ip_quality.report.regenerate")) {
                self.onRegenerate()
            }
            .disabled(self.phase != .idle)
            Button(self.tr("ui.ai_advisor.copy_report")) {
                self.onCopyReport()
            }
            Button(self.tr("ui.ip_quality.report.view_payload")) {
                self.onViewPayload()
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.app(size: T.FontSize.callout, weight: .medium))
                .foregroundStyle(self.nativeSecondaryLabel)
                .frame(width: 22, height: 22)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(self.tr("ui.ip_quality.report.more"))
    }

    private var generatingBody: some View {
        VStack(alignment: .leading, spacing: T.space8) {
            ForEach(0..<3, id: \.self) { index in
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
                    .frame(height: 10)
                    .frame(maxWidth: index == 2 ? 220 : .infinity, alignment: .leading)
            }
            HStack(spacing: T.space6) {
                ProgressView().controlSize(.mini)
                Text(verbatim: self.tr("ui.ip_quality.report.analyzing", self.validNodeCount))
                    .font(.app(size: T.FontSize.caption))
                    .foregroundStyle(self.nativeSecondaryLabel)
                Spacer(minLength: 0)
                Button(self.tr("ui.ip_quality.stop")) {
                    self.onStop()
                }
                .appBorderedButtonStyle()
                .controlSize(.small)
                .tint(self.nativeCritical)
            }
        }
    }

    private func errorBody(_ error: AIAdvisorError) -> some View {
        VStack(alignment: .leading, spacing: T.space8) {
            SheetNote(
                text: error.localizedMessage(language: self.language),
                tint: self.nativeCritical.opacity(T.Opacity.solid),
                symbol: "exclamationmark.triangle")
            if self.settings.networkRoute == .activeProxy,
               [.activeProxyUnavailable, .activeProxyRemoteUnsupported, .proxyUnavailable, .proxyAuthRequired, .networkCannotConnect, .networkTimeout].contains(error)
            {
                Text(self.tr("ui.ai_advisor.error.active_proxy_hint"))
                    .font(.app(size: T.FontSize.caption))
                    .foregroundStyle(self.nativeWarning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: T.space8) {
                if error.offersProxyRouteSwitch,
                   self.settings.networkRoute == .direct,
                   !self.settings.isLoopbackBaseURL
                {
                    Button {
                        self.onSwitchProxyAndRetry()
                    } label: {
                        Label(self.tr("ui.ai_advisor.error.switch_proxy_retry"), systemImage: "arrow.triangle.branch")
                    }
                    .appBorderedButtonStyle(prominent: true)
                    .controlSize(.small)
                }
                Button(self.tr("ui.ip_quality.report.retry")) {
                    self.onRetry()
                }
                .appBorderedButtonStyle()
                .controlSize(.small)
                Button(self.tr("ui.ip_quality.report.configure_ai")) {
                    self.onConfigureAI()
                }
                .appBorderedButtonStyle()
                .controlSize(.small)
            }
        }
    }

    private var unconfiguredBody: some View {
        VStack(alignment: .leading, spacing: T.space8) {
            Text(self.tr("ui.ip_quality.report.unconfigured_description"))
                .font(.app(size: T.FontSize.callout))
                .foregroundStyle(self.nativeSecondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
            Button(self.tr("ui.ip_quality.report.configure_ai")) {
                self.onConfigureAI()
            }
            .appBorderedButtonStyle(prominent: true)
            .controlSize(.small)
        }
    }

    private var readyBody: some View {
        HStack(spacing: T.space8) {
            Text(self.tr("ui.ip_quality.report.ready_description"))
                .font(.app(size: T.FontSize.callout))
                .foregroundStyle(self.nativeSecondaryLabel)
            Spacer(minLength: 0)
            Button(self.tr("ui.ip_quality.report.generate")) {
                self.onRegenerate()
            }
            .appBorderedButtonStyle(prominent: true)
            .controlSize(.small)
            .disabled(self.isBusy)
        }
    }

    private func fallbackBody(_ report: AIAdvisorReport) -> some View {
        VStack(alignment: .leading, spacing: T.space8) {
            HStack(alignment: .top, spacing: T.space6) {
                Image(systemName: "text.bubble")
                    .font(.app(size: T.FontSize.caption))
                    .foregroundStyle(self.nativeWarning)
                Text(self.tr("ui.ai_advisor.fallback_title"))
                    .font(.app(size: T.FontSize.caption, weight: .medium))
                    .foregroundStyle(self.nativeWarning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let text = report.fallbackText, !text.isEmpty {
                ScrollView {
                    Text(verbatim: text)
                        .font(.app(size: T.FontSize.callout))
                        .foregroundStyle(self.nativePrimaryLabel)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180)
            } else {
                Text(self.tr("ui.ai_advisor.fallback_empty"))
                    .font(.app(size: T.FontSize.callout))
                    .foregroundStyle(self.nativeSecondaryLabel)
            }
            HStack(spacing: T.space8) {
                Button(self.tr("ui.ai_advisor.copy_report")) {
                    self.onCopyReport()
                }
                .appBorderedButtonStyle()
                .controlSize(.small)
                Button(self.tr("ui.ip_quality.report.retry")) {
                    self.onRetry()
                }
                .appBorderedButtonStyle()
                .controlSize(.small)
                Spacer(minLength: 0)
            }
        }
    }

    private func reportBody(_ report: AIAdvisorReport) -> some View {
        VStack(alignment: .leading, spacing: T.space10) {
            self.summaryView(report.summary)
            if report.recommendedRankings.isEmpty {
                SheetNote(
                    text: self.tr("ui.ai_advisor.no_clear_pick"),
                    tint: self.nativeWarning,
                    symbol: "questionmark.circle")
            } else {
                self.recommendedList(report.recommendedRankings)
            }
            if !report.candidateRankings.isEmpty {
                self.tierDisclosure(
                    title: self.tr("ui.ai_advisor.tier.candidate"),
                    symbol: "scalemass",
                    tint: self.nativeInfo,
                    count: report.candidateRankings.count,
                    isExpanded: self.$showsCandidates,
                    items: report.candidateRankings)
            }
            if !report.avoidRankings.isEmpty {
                self.tierDisclosure(
                    title: self.tr("ui.ai_advisor.tier.avoid"),
                    symbol: "xmark.octagon",
                    tint: self.nativeCritical,
                    count: report.avoidRankings.count,
                    isExpanded: self.$showsAvoid,
                    items: report.avoidRankings)
            }
            if let gap = report.dataGapSuggestion?.trimmedNonEmpty {
                HStack(alignment: .top, spacing: T.space6) {
                    Image(systemName: "lightbulb")
                        .font(.app(size: T.FontSize.caption))
                        .foregroundStyle(self.nativeInfo)
                    Text(verbatim: self.tr("ui.ai_advisor.data_gap", gap))
                        .font(.app(size: T.FontSize.caption))
                        .foregroundStyle(self.nativeSecondaryLabel)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func summaryView(_ summary: String) -> some View {
        VStack(alignment: .leading, spacing: T.space4) {
            Text(verbatim: summary)
                .font(.app(size: T.FontSize.body))
                .foregroundStyle(self.nativePrimaryLabel)
                .lineLimit(self.summaryExpanded ? nil : 4)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if summary.count > 120 || summary.contains("\n") {
                Button(self.summaryExpanded
                    ? self.tr("ui.ip_quality.report.collapse")
                    : self.tr("ui.ip_quality.report.expand"))
                {
                    self.summaryExpanded.toggle()
                }
                .buttonStyle(.link)
                .controlSize(.small)
            }
        }
    }

    private func recommendedList(_ rankings: [AIAdvisorRankingItem]) -> some View {
        let visible = self.showsAllRecommended ? rankings : Array(rankings.prefix(3))
        return VStack(alignment: .leading, spacing: T.space8) {
            ForEach(Array(visible.enumerated()), id: \.element.id) { index, item in
                BatchIPQualityRecommendedRow(
                    item: item,
                    rank: index + 1,
                    report: self.nodeReports[item.nodeName],
                    sharedIPCount: self.sharedIPCounts[item.nodeName] ?? 1,
                    targetChecks: self.targetChecksByNode[item.nodeName] ?? [:],
                    isCurrent: self.destinationCurrent == item.nodeName,
                    canSwitch: self.eligibleNodes.contains(item.nodeName),
                    isSwitching: self.switchingNode == item.nodeName,
                    switchBusy: self.isBusy || self.switchingNode != nil,
                    onSwitch: { self.onSwitchNode(item.nodeName) })
            }
            if rankings.count > 3 {
                Button(self.showsAllRecommended
                    ? self.tr("ui.ip_quality.report.collapse")
                    : self.tr("ui.ip_quality.report.expand_all", rankings.count))
                {
                    self.showsAllRecommended.toggle()
                }
                .buttonStyle(.link)
                .controlSize(.small)
            }
        }
    }

    private func tierDisclosure(
        title: String,
        symbol: String,
        tint: Color,
        count: Int,
        isExpanded: Binding<Bool>,
        items: [AIAdvisorRankingItem]) -> some View
    {
        DisclosureGroup(isExpanded: isExpanded) {
            VStack(alignment: .leading, spacing: T.space6) {
                ForEach(items) { item in
                    self.compactRow(item)
                }
            }
            .padding(.top, T.space6)
        } label: {
            HStack(spacing: T.space6) {
                Image(systemName: symbol)
                    .font(.app(size: T.FontSize.caption))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.app(size: T.FontSize.caption, weight: .semibold))
                    .foregroundStyle(self.nativePrimaryLabel)
                Text(verbatim: "(\(count))")
                    .font(.appMono(size: T.FontSize.caption, weight: .medium))
                    .foregroundStyle(self.nativeSecondaryLabel)
                Spacer(minLength: 0)
            }
        }
        .tint(self.nativeSecondaryLabel)
    }

    private func compactRow(_ item: AIAdvisorRankingItem) -> some View {
        HStack(spacing: T.space6) {
            Text(verbatim: item.nodeName)
                .font(.app(size: T.FontSize.caption, weight: .semibold))
                .foregroundStyle(self.nativePrimaryLabel)
                .lineLimit(1)
                .truncationMode(.middle)
            if !item.headline.isEmpty {
                Text(verbatim: item.headline)
                    .font(.app(size: T.FontSize.caption))
                    .foregroundStyle(self.nativeSecondaryLabel)
                    .lineLimit(1)
            }
            if let caution = item.cautions.first {
                Text(verbatim: caution)
                    .font(.app(size: T.FontSize.caption))
                    .foregroundStyle(self.nativeSecondaryLabel)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct BatchIPQualityRecommendedRow: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel

    let item: AIAdvisorRankingItem
    let rank: Int
    let report: NodeIPQualityReport?
    let sharedIPCount: Int
    let targetChecks: [BatchAIUnlockTarget: NodeTargetCheckRecord]
    let isCurrent: Bool
    let canSwitch: Bool
    let isSwitching: Bool
    let switchBusy: Bool
    let onSwitch: () -> Void

    @State private var isExpanded = false

    private var rankTint: Color {
        switch self.rank {
        case 1: self.nativePositive
        case 2: self.nativeInfo
        case 3: self.nativeTeal
        default: self.nativeSecondaryLabel
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: T.space6) {
            HStack(alignment: .top, spacing: T.space8) {
                Text(verbatim: "\(self.rank)")
                    .font(.appMono(size: T.FontSize.caption, weight: .bold))
                    .foregroundStyle(self.rankTint)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(self.rankTint.opacity(0.16)))
                    .fixedSize()
                VStack(alignment: .leading, spacing: T.space4) {
                    HStack(spacing: T.space6) {
                        Text(verbatim: self.item.nodeName)
                            .font(.app(size: T.FontSize.callout, weight: .semibold))
                            .foregroundStyle(self.nativePrimaryLabel)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(self.item.nodeName)
                        Spacer(minLength: 0)
                    }
                    if !self.item.headline.isEmpty {
                        Text(verbatim: self.item.headline)
                            .font(.app(size: T.FontSize.caption))
                            .foregroundStyle(self.nativeSecondaryLabel)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    self.evidenceRow
                }
                .contentShape(Rectangle())
                .onTapGesture { self.isExpanded.toggle() }
                self.switchControl
            }
            if self.isExpanded {
                VStack(alignment: .leading, spacing: T.space4) {
                    ForEach(Array(self.item.highlights.enumerated()), id: \.offset) { _, highlight in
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
                    ForEach(Array(self.item.cautions.enumerated()), id: \.offset) { _, caution in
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
                    if !self.item.detail.isEmpty {
                        Text(verbatim: self.item.detail)
                            .font(.app(size: T.FontSize.caption))
                            .foregroundStyle(self.nativeSecondaryLabel)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .padding(.leading, 30)
            }
        }
        .padding(T.space8)
        .background(
            RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous)
                .fill(self.isCurrent ? self.nativeAccent.opacity(0.06) : self.nativeHoverFill.opacity(0.04)))
    }

    private var evidenceRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: T.space4) {
                ForEach([BatchAIUnlockTarget.geminiAndGoogle, .googleLocation, .chatGPT, .claude]) { target in
                    let record = self.targetChecks[target]
                    let help = BatchIPQualityPresentation.targetHelpText(
                        target: target,
                        record: record,
                        primaryIP: self.report?.primaryIP,
                        language: self.language)
                    BatchIPQualityUnlockBadge(
                        target: target,
                        record: record,
                        helpText: help)
                }
                if let report = self.report {
                    if let score = report.fraudScore {
                        AIAdvisorChip(
                            text: self.tr("ui.ip_quality.fact.risk", score),
                            tint: BatchIPQualityPresentation.scoreTint(for: score))
                    } else {
                        AIAdvisorChip(
                            text: self.tr("ui.ai_advisor.fact.no_score"),
                            tint: self.nativeSecondaryLabel)
                    }
                    if report.ipType != .unknown {
                        AIAdvisorChip(
                            text: self.tr(BatchIPQualityPresentation.shortTypeTitleKey(for: report.ipType)),
                            tint: self.typeTint(report.ipType))
                    }
                    if report.isNative {
                        AIAdvisorChip(text: self.tr("ui.ip_quality.fact.native"), tint: self.nativePositive)
                    } else if case .broadcast = report.ipOrigin {
                        AIAdvisorChip(text: self.tr("ui.ip_quality.fact.broadcast"), tint: self.nativeWarning)
                    }
                }
                if self.sharedIPCount > 1 {
                    AIAdvisorChip(
                        text: self.tr("ui.ip_quality.fact.shared_exit", self.sharedIPCount),
                        tint: self.nativeWarning)
                }
                if self.report?.alternateEgressIP != nil {
                    AIAdvisorChip(text: self.tr("ui.batch_ip_quality.split_egress"), tint: self.nativeInfo)
                }
            }
        }
    }

    private func typeTint(_ type: EgressIPType) -> Color {
        switch type {
        case .residential, .mobile: self.nativePositive
        case .isp: self.nativeTeal
        case .hosting: self.nativeWarning
        default: self.nativeSecondaryLabel
        }
    }

    @ViewBuilder
    private var switchControl: some View {
        if self.isCurrent {
            Text(self.tr("ui.batch_unlock.current_badge"))
                .font(.app(size: T.FontSize.caption, weight: .medium))
                .foregroundStyle(self.nativeAccent)
                .padding(.horizontal, T.space6)
                .padding(.vertical, T.space2)
                .background(self.nativeAccent.opacity(0.12), in: Capsule(style: .continuous))
                .fixedSize()
        } else if self.canSwitch {
            Button {
                self.onSwitch()
            } label: {
                if self.isSwitching {
                    ProgressView().controlSize(.mini)
                } else {
                    Text(self.tr("ui.ai_advisor.use_node"))
                        .font(.app(size: T.FontSize.caption, weight: .medium))
                }
            }
            .appBorderedButtonStyle()
            .controlSize(.small)
            .disabled(self.switchBusy)
            .fixedSize()
        }
    }
}
