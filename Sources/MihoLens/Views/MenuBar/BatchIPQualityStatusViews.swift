import AppKit
import SwiftUI

enum BatchIPQualityStatusKind: Equatable {
    case supported
    case restricted
    case warning
    case unavailable
}

enum BatchIPQualityPresentation {
    static func statusKind(for result: SiteCheckResult) -> BatchIPQualityStatusKind {
        switch result {
        case .regionSupported, .reachable:
            .supported
        case let .regionRestricted(code):
            code == "CN" ? .warning : .restricted
        case let .unconfirmed(issue):
            issue == .accessDenied ? .restricted : .warning
        case .indeterminate:
            .warning
        case .timeout, .unreachable, .proxyUnavailable, .proxyAuthRequired, .controllerError:
            .unavailable
        }
    }

    static func iconName(for kind: BatchIPQualityStatusKind) -> String {
        switch kind {
        case .supported: "checkmark.circle.fill"
        case .restricted: "xmark.circle.fill"
        case .warning: "exclamationmark.circle.fill"
        case .unavailable: "minus"
        }
    }

    static func tint(for kind: BatchIPQualityStatusKind) -> Color {
        switch kind {
        case .supported: Color(nsColor: .systemGreen)
        case .restricted: Color(nsColor: .systemRed)
        case .warning: Color(nsColor: .systemOrange)
        case .unavailable: Color(nsColor: .tertiaryLabelColor)
        }
    }

    static func statusText(for result: SiteCheckResult, language: AppLanguage) -> String {
        switch result {
        case let .regionSupported(code):
            L10n.t("ui.sites.supported", language: language, code)
        case let .regionRestricted(code):
            code.map { L10n.t("ui.sites.restricted_region", language: language, $0) }
                ?? L10n.t("ui.sites.restricted", language: language)
        case let .unconfirmed(issue):
            issue.title(language: language)
        case .indeterminate:
            L10n.t("ui.sites.indeterminate", language: language)
        case .timeout:
            L10n.t("ui.common.timeout", language: language)
        case .unreachable, .proxyUnavailable, .proxyAuthRequired, .controllerError:
            L10n.t("ui.sites.unreachable", language: language)
        case let .reachable(ms):
            L10n.t("ui.common.latency_ms", language: language, ms)
        }
    }

    static func googleRegion(from checks: [BatchAIUnlockTarget: NodeTargetCheckRecord]) -> String? {
        if let record = checks[.googleLocation] {
            switch record.result {
            case let .regionSupported(code):
                return code
            case let .regionRestricted(code):
                return code ?? "CN"
            default:
                return nil
            }
        }
        if let record = checks[.geminiAndGoogle], let google = record.googleLocation {
            switch google {
            case let .regionSupported(code):
                return code
            case let .regionRestricted(code):
                return code ?? "CN"
            default:
                return nil
            }
        }
        return nil
    }

    static func googleKind(from checks: [BatchAIUnlockTarget: NodeTargetCheckRecord]) -> BatchIPQualityStatusKind? {
        if let record = checks[.googleLocation] {
            switch record.result {
            case .regionSupported:
                return self.googleRegion(from: checks) == "CN" ? .restricted : .supported
            case .regionRestricted:
                return .restricted
            case let .unconfirmed(issue):
                return issue == .accessDenied ? .restricted : .warning
            case .indeterminate:
                return .warning
            case .timeout, .unreachable, .proxyUnavailable, .proxyAuthRequired, .controllerError:
                return .unavailable
            case .reachable:
                return .supported
            }
        }
        if let record = checks[.geminiAndGoogle], let google = record.googleLocation {
            return self.statusKind(for: google)
        }
        return nil
    }

    static func shortTypeTitleKey(for type: EgressIPType) -> String {
        "ui.ip_quality.type.\(type.rawValue)"
    }

    static func scoreTint(for score: Int) -> Color {
        switch score {
        case ...15: Color(nsColor: .systemGreen)
        case 16...39: Color(nsColor: .systemTeal)
        case 40...69: Color(nsColor: .systemOrange)
        default: Color(nsColor: .systemRed)
        }
    }

    static func targetHelpText(
        target: BatchAIUnlockTarget,
        record: NodeTargetCheckRecord?,
        primaryIP: String?,
        language: AppLanguage) -> String
    {
        let name: String = switch target {
        case .geminiAndGoogle: "Gemini"
        case .googleLocation: "Google"
        case .chatGPT: "ChatGPT"
        case .claude: "Claude"
        }
        let status: String
        if let record {
            status = self.statusText(for: record.result, language: language)
        } else {
            status = L10n.t("ui.ip_quality.status.not_tested", language: language)
        }
        var text = "\(name)：\(status)"
        if let record, let observed = record.observedIP, let primaryIP,
           let observedCanonical = BatchIPQualityProbe.canonicalIP(observed),
           let primaryCanonical = BatchIPQualityProbe.canonicalIP(primaryIP),
           observedCanonical != primaryCanonical
        {
            text += " · " + L10n.t("ui.ip_quality.egress_mismatch_hint", language: language, observed)
        }
        return text
    }

    static func googleHelpText(
        checks: [BatchAIUnlockTarget: NodeTargetCheckRecord],
        primaryIP: String?,
        language: AppLanguage) -> String
    {
        let code = self.googleRegion(from: checks)
        let status: String
        if code == "CN" {
            status = L10n.t("ui.batch_unlock.google_cn", language: language)
        } else if let code {
            status = L10n.t("ui.sites.supported", language: language, code)
        } else {
            status = L10n.t("ui.ip_quality.status.unconfirmed", language: language)
        }
        var text = "Google：\(status)"
        let observed = checks[.googleLocation]?.observedIP ?? checks[.geminiAndGoogle]?.observedIP
        if let observed, let primaryIP,
           let observedCanonical = BatchIPQualityProbe.canonicalIP(observed),
           let primaryCanonical = BatchIPQualityProbe.canonicalIP(primaryIP),
           observedCanonical != primaryCanonical
        {
            text += " · " + L10n.t("ui.ip_quality.egress_mismatch_hint", language: language, observed)
        }
        return text
    }
}

struct BatchIPQualityStatusIcon: View {
    let kind: BatchIPQualityStatusKind?
    let helpText: String
    var size: CGFloat = 13
    var isChecking = false
    var isPending = false

    var body: some View {
        Group {
            if self.isChecking {
                ProgressView().controlSize(.mini)
            } else if self.isPending {
                Circle()
                    .fill(Color(nsColor: .tertiaryLabelColor).opacity(0.55))
                    .frame(width: 5, height: 5)
            } else if let kind {
                Image(systemName: BatchIPQualityPresentation.iconName(for: kind))
                    .font(.system(size: self.size, weight: .semibold))
                    .foregroundStyle(BatchIPQualityPresentation.tint(for: kind))
            } else {
                Image(systemName: "minus")
                    .font(.system(size: self.size, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .tertiaryLabelColor))
            }
        }
        .frame(width: 18, height: 18)
        .help(self.helpText)
        .accessibilityLabel(self.helpText)
    }
}

struct BatchIPQualityScoreBadge: View {
    let score: Int?
    let tier: NodeIPPurityTier
    let language: AppLanguage

    var body: some View {
        if let score {
            let tint = BatchIPQualityPresentation.scoreTint(for: score)
            Text(verbatim: "\(score)")
                .font(.appMono(size: MenuBarLayoutTokens.FontSize.caption, weight: .bold))
                .foregroundStyle(tint)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(tint.opacity(0.13), in: Capsule(style: .continuous))
                .help(L10n.t("ui.batch_ip_quality.tooltip_score", language: self.language, score, L10n.t(self.tier.titleKey, language: self.language)))
        } else {
            Text(verbatim: "—")
                .font(.appMono(size: MenuBarLayoutTokens.FontSize.caption))
                .foregroundStyle(Color(nsColor: .tertiaryLabelColor))
        }
    }
}

struct BatchIPQualityTypeLabel: View {
    let type: EgressIPType
    let isNative: Bool
    let language: AppLanguage

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Text(verbatim: self.type == .unknown
                ? "—"
                : L10n.t(BatchIPQualityPresentation.shortTypeTitleKey(for: self.type), language: self.language))
                .font(.app(size: MenuBarLayoutTokens.FontSize.caption, weight: .medium))
                .foregroundStyle(self.type == .unknown ? Color(nsColor: .tertiaryLabelColor) : self.tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if self.isNative {
                Circle()
                    .fill(Color(nsColor: .systemGreen))
                    .frame(width: 4, height: 4)
                    .offset(x: 3, y: -2)
            }
        }
        .help(self.helpText)
        .accessibilityLabel(self.helpText)
    }

    private var tint: Color {
        switch self.type {
        case .residential, .mobile: Color(nsColor: .systemGreen)
        case .isp: Color(nsColor: .systemTeal)
        case .hosting: Color(nsColor: .systemOrange)
        default: Color(nsColor: .secondaryLabelColor)
        }
    }

    private var helpText: String {
        var parts: [String] = []
        if self.type != .unknown {
            parts.append(L10n.t("ui.egress.type." + self.type.rawValue, language: self.language))
        }
        if self.isNative {
            parts.append(L10n.t("ui.ip_quality.fact.native", language: self.language))
        }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }
}

struct BatchIPQualityUnlockBadge: View {
    let target: BatchAIUnlockTarget
    let record: NodeTargetCheckRecord?
    let helpText: String

    private var label: String {
        switch self.target {
        case .geminiAndGoogle: "Gemini"
        case .googleLocation: "Google"
        case .chatGPT: "GPT"
        case .claude: "Claude"
        }
    }

    private var kind: BatchIPQualityStatusKind? {
        self.record.map { BatchIPQualityPresentation.statusKind(for: $0.result) }
    }

    private var tint: Color {
        self.kind.map { BatchIPQualityPresentation.tint(for: $0) } ?? Color(nsColor: .tertiaryLabelColor)
    }

    var body: some View {
        HStack(spacing: 2) {
            BatchIPQualityStatusIcon(
                kind: self.kind,
                helpText: self.helpText,
                size: 10)
                .frame(width: 14, height: 14)
            Text(verbatim: self.label)
                .font(.app(size: MenuBarLayoutTokens.FontSize.micro, weight: .medium))
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                .lineLimit(1)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .background(self.tint.opacity(0.10), in: Capsule(style: .continuous))
        .help(self.helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(self.helpText)
    }
}
