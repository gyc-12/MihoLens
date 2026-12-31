import Foundation

enum SiteCheckResult: Equatable, Sendable {
    case reachable(Int), timeout, unreachable, controllerError
    case regionSupported(String), regionRestricted(String?), indeterminate, proxyUnavailable, proxyAuthRequired
    case unconfirmed(RegionCheckIssue)
}

enum RegionCheckIssue: Equatable, Sendable {
    case login, verification, challenge, accessDenied, rateLimited
    case missingRegion, missingFlag(String), flagOff(String?), conflicting
    case httpStatus(Int), redirectLimit, unexpectedPage, nonHTML, responseTooLarge, invalidResponse

    func title(language: AppLanguage) -> String {
        switch self {
        case .login: L10n.t("ui.sites.issue.login", language: language)
        case .verification: L10n.t("ui.sites.issue.verification", language: language)
        case .challenge: L10n.t("ui.sites.issue.challenge", language: language)
        case .accessDenied: L10n.t("ui.sites.issue.access_denied", language: language)
        case .rateLimited: L10n.t("ui.sites.issue.rate_limited", language: language)
        case .missingRegion: L10n.t("ui.sites.issue.region", language: language)
        case let .missingFlag(code): L10n.t("ui.sites.issue.flag", language: language, code)
        case let .flagOff(code): L10n.t("ui.sites.issue.flag_off", language: language) + (code.map { " · \($0)" } ?? "")
        case .conflicting: L10n.t("ui.sites.issue.conflict", language: language)
        case let .httpStatus(status): "HTTP \(status)"
        case .redirectLimit: L10n.t("ui.sites.issue.redirect_limit", language: language)
        case .unexpectedPage: L10n.t("ui.sites.issue.unexpected_page", language: language)
        case .nonHTML: L10n.t("ui.sites.issue.non_html", language: language)
        case .responseTooLarge: L10n.t("ui.sites.issue.too_large", language: language)
        case .invalidResponse: L10n.t("ui.sites.issue.response", language: language)
        }
    }
}
