import SwiftUI

private typealias T = MenuBarLayoutTokens

enum BatchIPQualityMatrixColumn {
    static let rank: CGFloat = 20
    static let risk: CGFloat = 40
    static let type: CGFloat = 44
    static let target: CGFloat = 34
    static let targetSpacing: CGFloat = 4
    static let targetGroupWidth = target * 4 + targetSpacing * 3
    static let latency: CGFloat = 44
    static let rowHeight: CGFloat = 32
    static let mergedStatusWidth = risk + type + targetGroupWidth
}

struct BatchIPQualityMatrixHeaderRow: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel

    var body: some View {
        HStack(spacing: 0) {
            Text(self.tr("ui.ip_quality.column.rank"))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(width: BatchIPQualityMatrixColumn.rank, alignment: .leading)
                .padding(.trailing, T.space4)
            Text(self.tr("ui.ip_quality.column.node"))
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(self.tr("ui.ip_quality.column.risk"))
                .frame(width: BatchIPQualityMatrixColumn.risk, alignment: .center)
            Text(self.tr("ui.ip_quality.column.type"))
                .frame(width: BatchIPQualityMatrixColumn.type, alignment: .center)
            HStack(spacing: BatchIPQualityMatrixColumn.targetSpacing) {
                Text(verbatim: "Gemini")
                    .font(.app(size: T.FontSize.micro, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: BatchIPQualityMatrixColumn.target, alignment: .center)
                Text(verbatim: "Google")
                    .font(.app(size: T.FontSize.micro, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: BatchIPQualityMatrixColumn.target, alignment: .center)
                Text(verbatim: "GPT")
                    .font(.app(size: T.FontSize.micro, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: BatchIPQualityMatrixColumn.target, alignment: .center)
                Text(verbatim: "Claude")
                    .font(.app(size: T.FontSize.micro, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: BatchIPQualityMatrixColumn.target, alignment: .center)
            }
            Text(self.tr("ui.ip_quality.column.latency"))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(width: BatchIPQualityMatrixColumn.latency, alignment: .trailing)
        }
        .font(.app(size: T.FontSize.caption, weight: .medium))
        .foregroundStyle(.secondary)
        .frame(height: 22)
    }
}

struct BatchIPQualityMatrixRow: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel

    let item: BatchIPQualityNodeItem
    let rank: Int?
    let realLatencyMs: Int?
    let targetChecks: [BatchAIUnlockTarget: NodeTargetCheckRecord]
    let isCurrent: Bool
    let isExpanded: Bool
    let showsDivider: Bool
    let onToggleExpand: () -> Void

    @State private var isHovered = false

    private var report: NodeIPQualityReport? {
        self.item.status.report
    }

    private var isPendingNode: Bool {
        if case .pending = self.item.status { return true }
        return false
    }

    private var isCheckingNode: Bool {
        if case .checking = self.item.status { return true }
        return false
    }

    private var rowBackground: Color {
        if self.isCurrent {
            return self.nativeAccent.opacity(0.08)
        }
        if self.isExpanded || self.isHovered {
            return self.nativeHoverFill.opacity(0.06)
        }
        return .clear
    }

    var body: some View {
        HStack(spacing: 0) {
            self.rankCell
            self.nodeCell
            if case let .failed(reason, _, _, _) = self.item.status {
                Text(verbatim: self.tr(reason.titleKey))
                    .font(.app(size: T.FontSize.caption))
                    .foregroundStyle(self.nativeSecondaryLabel)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: BatchIPQualityMatrixColumn.mergedStatusWidth, alignment: .leading)
                    .help(self.tr(reason.titleKey))
            } else {
                self.riskCell
                self.typeCell
                HStack(spacing: BatchIPQualityMatrixColumn.targetSpacing) {
                    self.targetCell(.geminiAndGoogle)
                    self.googleCell
                    self.targetCell(.chatGPT)
                    self.targetCell(.claude)
                }
            }
            self.latencyCell
        }
        .frame(height: BatchIPQualityMatrixColumn.rowHeight)
        .contentShape(Rectangle())
        .onTapGesture { self.onToggleExpand() }
        .background(self.rowBackground, in: RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous))
        .overlay(alignment: .bottom) {
            if self.showsDivider {
                Divider().opacity(0.4)
            }
        }
        .onHover { self.isHovered = $0 }
        .help(self.rowTooltip)
    }

    private var rankCell: some View {
        Text(verbatim: self.rank.map(String.init) ?? " ")
            .font(.appMono(size: T.FontSize.caption, weight: .medium))
            .foregroundStyle(self.nativeSecondaryLabel)
            .lineLimit(1)
            .frame(width: BatchIPQualityMatrixColumn.rank, alignment: .leading)
            .padding(.trailing, T.space4)
    }

    private var nodeCell: some View {
        HStack(spacing: T.space4) {
            Text(verbatim: self.item.nodeName)
                .font(.app(size: T.FontSize.callout, weight: self.isCurrent ? .semibold : .regular))
                .foregroundStyle(self.nativePrimaryLabel)
                .lineLimit(1)
                .truncationMode(.middle)
            if let code = self.report?.countryCode {
                Text(verbatim: code)
                    .font(.appMono(size: T.FontSize.caption))
                    .foregroundStyle(self.nativeSecondaryLabel)
                    .lineLimit(1)
                    .fixedSize()
            }
            if self.isCurrent {
                Text(self.tr("ui.batch_unlock.current_badge"))
                    .font(.app(size: T.FontSize.micro, weight: .semibold))
                    .foregroundStyle(self.nativeAccent)
                    .padding(.horizontal, T.space4)
                    .padding(.vertical, 1)
                    .background(self.nativeAccent.opacity(0.12), in: Capsule(style: .continuous))
                    .fixedSize()
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, T.space6)
    }

    @ViewBuilder
    private var riskCell: some View {
        if let report = self.report {
            BatchIPQualityScoreBadge(score: report.fraudScore, tier: report.purityTier, language: self.language)
                .frame(width: BatchIPQualityMatrixColumn.risk, alignment: .center)
        } else {
            Text(verbatim: "—")
                .font(.appMono(size: T.FontSize.caption))
                .foregroundStyle(self.nativeTertiaryLabel)
                .frame(width: BatchIPQualityMatrixColumn.risk, alignment: .center)
        }
    }

    @ViewBuilder
    private var typeCell: some View {
        if let report = self.report {
            BatchIPQualityTypeLabel(type: report.ipType, isNative: report.isNative, language: self.language)
                .frame(width: BatchIPQualityMatrixColumn.type, alignment: .center)
        } else {
            Text(verbatim: "—")
                .font(.app(size: T.FontSize.caption))
                .foregroundStyle(self.nativeTertiaryLabel)
                .frame(width: BatchIPQualityMatrixColumn.type, alignment: .center)
        }
    }

    @ViewBuilder
    private func targetCell(_ target: BatchAIUnlockTarget) -> some View {
        let record = self.targetChecks[target]
        let help = BatchIPQualityPresentation.targetHelpText(
            target: target,
            record: record,
            primaryIP: self.report?.primaryIP,
            language: self.language)
        BatchIPQualityStatusIcon(
            kind: record.map { BatchIPQualityPresentation.statusKind(for: $0.result) },
            helpText: help,
            isChecking: record == nil && self.isCheckingNode,
            isPending: record == nil && self.isPendingNode)
            .frame(width: BatchIPQualityMatrixColumn.target, alignment: .center)
    }

    @ViewBuilder
    private var googleCell: some View {
        let help = BatchIPQualityPresentation.googleHelpText(
            checks: self.targetChecks,
            primaryIP: self.report?.primaryIP,
            language: self.language)
        let hasGoogleData = self.targetChecks[.googleLocation] != nil || self.targetChecks[.geminiAndGoogle]?.googleLocation != nil
        if !hasGoogleData && (self.isCheckingNode || self.isPendingNode) {
            BatchIPQualityStatusIcon(
                kind: nil,
                helpText: help,
                isChecking: self.isCheckingNode,
                isPending: self.isPendingNode)
                .frame(width: BatchIPQualityMatrixColumn.target, alignment: .center)
        } else if let code = BatchIPQualityPresentation.googleRegion(from: self.targetChecks) {
            Text(verbatim: code)
                .font(.appMono(size: T.FontSize.caption, weight: .semibold))
                .foregroundStyle(code == "CN" ? self.nativeCritical : self.nativePositive)
                .lineLimit(1)
                .frame(width: BatchIPQualityMatrixColumn.target, alignment: .center)
                .help(help)
                .accessibilityLabel(help)
        } else {
            Text(verbatim: "—")
                .font(.appMono(size: T.FontSize.caption))
                .foregroundStyle(self.nativeTertiaryLabel)
                .frame(width: BatchIPQualityMatrixColumn.target, alignment: .center)
                .help(help)
                .accessibilityLabel(help)
        }
    }

    private var latencyCell: some View {
        Text(verbatim: self.realLatencyMs.map { "\($0) ms" } ?? "—")
            .font(.appMono(size: T.FontSize.caption))
            .foregroundStyle(self.realLatencyMs != nil ? self.nativeSecondaryLabel : self.nativeTertiaryLabel)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(width: BatchIPQualityMatrixColumn.latency, alignment: .trailing)
    }

    private var rowTooltip: String {
        switch self.item.status {
        case let .completed(report, _):
            let ip = report.primaryIP
            let location = report.locationSummary
            return [self.item.nodeName, ip, location].compactMap { $0?.trimmedNonEmpty }.joined(separator: "\n")
        case let .failed(reason, _, _, _):
            return "\(self.item.nodeName)\n\(self.tr(reason.titleKey))"
        case .pending, .checking:
            return self.item.nodeName
        }
    }
}
