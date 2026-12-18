import Foundation

enum ReachabilitySite: String, CaseIterable, Identifiable, Sendable {
    case gemini = "Gemini"
    case chatGPTRegion = "ChatGPTRegion"
    case claudeRegion = "ClaudeRegion"
    case chatGPT = "ChatGPT"
    case youtube = "YouTube"

    var id: Self { self }

    var displayName: String {
        switch self {
        case .gemini: "Gemini"
        case .chatGPTRegion, .chatGPT: "ChatGPT"
        case .claudeRegion: "Claude"
        case .youtube: "YouTube"
        }
    }

    var url: String {
        switch self {
        case .gemini: GeminiRegionProbe.url
        case .chatGPTRegion, .chatGPT: GeminiRegionProbe.chatGPTURL
        case .claudeRegion: NetworkDiagnosticsProbe.claudeURL
        case .youtube: "https://www.youtube.com/"
        }
    }

    func check(group: String?, client: any MihomoAPITransporting, proxyHost: String?) async -> SiteCheckResult {
        switch self {
        case .gemini:
            return await GeminiRegionProbe.check(client: client, host: proxyHost)
        case .chatGPTRegion:
            return await GeminiRegionProbe.checkChatGPT(client: client, host: proxyHost)
        case .claudeRegion:
            return await NetworkDiagnosticsProbe.checkClaude(client: client, host: proxyHost)
        case .chatGPT, .youtube:
            guard let group else { return .controllerError }
            do {
                let response: DelayMeasurement = try await client.request(
                    .proxyDelay(name: group, url: url, timeout: 8000, expected: "200-399"))
                guard let delay = response.value, delay > 0 else { return .unreachable }
                return .reachable(delay)
            } catch APIError.statusCode(504, _) { return .timeout }
            catch APIError.statusCode(503, _) { return .unreachable }
            catch { return .controllerError }
        }
    }
}

enum SiteCheckResult: Equatable, Sendable {
    case reachable(Int), timeout, unreachable, controllerError
    case regionSupported(String), regionRestricted(String?), indeterminate, proxyUnavailable, proxyAuthRequired
    case unconfirmed(RegionCheckIssue)
}

enum RegionCheckIssue: Equatable, Sendable {
    case login, verification, missingRegion, missingFlag(String), flagOff(String?), conflicting
    case httpStatus(Int), redirectLimit, unexpectedPage, nonHTML, responseTooLarge, invalidResponse

    func title(language: AppLanguage) -> String {
        switch self {
        case .login: L10n.t("ui.sites.issue.login", language: language)
        case .verification: L10n.t("ui.sites.issue.verification", language: language)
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
