import Darwin
import Foundation
import Security

enum AIAdvisorProtocol: String, CaseIterable, Identifiable, Sendable {
    case openAICompatible = "openai_compatible"
    case anthropic
    case gemini

    var id: Self { self }

    var titleKey: String {
        "ui.ai_advisor.protocol.\(self.rawValue)"
    }

    var requiresAPIKey: Bool {
        self != .openAICompatible
    }
}

enum AIAdvisorNetworkRoute: String, CaseIterable, Identifiable, Sendable {
    case direct
    case activeProxy = "active_proxy"
    case system

    var id: Self { self }

    var titleKey: String {
        "ui.ai_advisor.route.\(self.rawValue)"
    }
}

enum AIAdvisorPreset: String, CaseIterable, Identifiable, Sendable {
    case openAICompatible = "openai_compatible"
    case openAI = "openai"
    case claude
    case gemini
    case ollama

    var id: Self { self }

    var titleKey: String {
        "ui.ai_advisor.preset.\(self.rawValue)"
    }

    var providerProtocol: AIAdvisorProtocol {
        switch self {
        case .openAICompatible, .openAI, .ollama: .openAICompatible
        case .claude: .anthropic
        case .gemini: .gemini
        }
    }

    var baseURL: String {
        switch self {
        case .openAICompatible: "https://api.deepseek.com/v1"
        case .openAI: "https://api.openai.com/v1"
        case .claude: "https://api.anthropic.com"
        case .gemini: "https://generativelanguage.googleapis.com"
        case .ollama: "http://127.0.0.1:11434/v1"
        }
    }

    var model: String {
        switch self {
        case .openAICompatible: "deepseek-chat"
        case .openAI: "gpt-4.1-mini"
        case .claude: "claude-sonnet-4-5"
        case .gemini: "gemini-2.5-flash"
        case .ollama: "qwen2.5:14b"
        }
    }

    var networkRoute: AIAdvisorNetworkRoute {
        switch self {
        case .openAICompatible, .ollama: .direct
        case .openAI, .claude, .gemini: .activeProxy
        }
    }

    var allowsEmptyKey: Bool {
        self == .ollama
    }

    func apply(to settings: inout AIAdvisorSettings) {
        settings.providerProtocol = self.providerProtocol
        settings.baseURL = self.baseURL
        settings.model = self.model
        settings.networkRoute = self.networkRoute
    }
}

enum AIAdvisorScenario: String, CaseIterable, Identifiable, Sendable {
    case aiPrimary = "ai_primary"
    case strictRisk = "strict_risk"
    case dailyLowLatency = "daily_low_latency"
    case custom

    var id: Self { self }

    var titleKey: String {
        "ui.ai_advisor.scenario.\(self.rawValue)"
    }
}

struct AIAdvisorSettings: Equatable, Sendable {
    static let protocolKey = "miholens.ai_advisor.protocol"
    static let baseURLKey = "miholens.ai_advisor.baseURL"
    static let modelKey = "miholens.ai_advisor.model"
    static let routeKey = "miholens.ai_advisor.route"
    static let redactKey = "miholens.ai_advisor.redact"
    static let storedKeyAccountsKey = "miholens.ai_advisor.storedKeyAccounts.v1"
    static let defaultPreset: AIAdvisorPreset = .openAICompatible

    var providerProtocol: AIAdvisorProtocol
    var baseURL: String
    var model: String
    var networkRoute: AIAdvisorNetworkRoute
    var redactSensitiveData: Bool

    init(
        providerProtocol: AIAdvisorProtocol = AIAdvisorSettings.defaultPreset.providerProtocol,
        baseURL: String = AIAdvisorSettings.defaultPreset.baseURL,
        model: String = AIAdvisorSettings.defaultPreset.model,
        networkRoute: AIAdvisorNetworkRoute = AIAdvisorSettings.defaultPreset.networkRoute,
        redactSensitiveData: Bool = true)
    {
        self.providerProtocol = providerProtocol
        self.baseURL = baseURL
        self.model = model
        self.networkRoute = networkRoute
        self.redactSensitiveData = redactSensitiveData
    }

    init(defaults: UserDefaults) {
        let defaultPreset = Self.defaultPreset
        self.providerProtocol = defaults.string(forKey: Self.protocolKey)
            .flatMap(AIAdvisorProtocol.init(rawValue:)) ?? defaultPreset.providerProtocol
        self.baseURL = defaults.string(forKey: Self.baseURLKey) ?? defaultPreset.baseURL
        self.model = defaults.string(forKey: Self.modelKey) ?? defaultPreset.model
        self.networkRoute = defaults.string(forKey: Self.routeKey)
            .flatMap(AIAdvisorNetworkRoute.init(rawValue:)) ?? defaultPreset.networkRoute
        self.redactSensitiveData = defaults.object(forKey: Self.redactKey) as? Bool ?? true
    }

    func save(to defaults: UserDefaults) {
        defaults.set(self.providerProtocol.rawValue, forKey: Self.protocolKey)
        defaults.set(self.baseURL.trimmed, forKey: Self.baseURLKey)
        defaults.set(self.model.trimmed, forKey: Self.modelKey)
        defaults.set(self.networkRoute.rawValue, forKey: Self.routeKey)
        defaults.set(self.redactSensitiveData, forKey: Self.redactKey)
    }

    static func removeAll(from defaults: UserDefaults) {
        for key in [protocolKey, baseURLKey, modelKey, routeKey, redactKey, storedKeyAccountsKey] {
            defaults.removeObject(forKey: key)
        }
    }

    static func storedKeyAccounts(in defaults: UserDefaults) -> Set<String> {
        Set(defaults.stringArray(forKey: Self.storedKeyAccountsKey) ?? [])
    }

    static func setStoredKeyAccount(_ account: String, hasKey: Bool, in defaults: UserDefaults) {
        var accounts = Self.storedKeyAccounts(in: defaults)
        if hasKey {
            accounts.insert(account)
        } else {
            accounts.remove(account)
        }
        defaults.set(Array(accounts).sorted(), forKey: Self.storedKeyAccountsKey)
    }

    static func hasStoredKey(account: String, in defaults: UserDefaults) -> Bool {
        Self.storedKeyAccounts(in: defaults).contains(account)
    }

    /// Loads the key scoped to the current normalized endpoint; invalid endpoints and unset accounts return empty.
    static func loadStoredKey(for settings: AIAdvisorSettings, store: any AIAdvisorAPIKeyStore) -> String {
        guard let account = try? settings.keychainAccount() else { return "" }
        return (try? store.read(account: account)) ?? ""
    }

    /// Non-secret UI status derived from UserDefaults so views never read the keychain while rendering.
    static func configuredState(in defaults: UserDefaults) -> (configured: Bool, model: String) {
        let settings = Self(defaults: defaults)
        guard let account = try? settings.keychainAccount() else {
            return (false, settings.trimmedModel)
        }
        let hasKey = Self.hasStoredKey(account: account, in: defaults)
        return (settings.isConfigured(apiKey: hasKey ? "stored" : ""), settings.trimmedModel)
    }

    var trimmedBaseURL: String {
        var value = self.baseURL.trimmed
        while value.hasSuffix("/") {
            value.removeLast()
        }
        return value
    }

    var trimmedModel: String {
        self.model.trimmed
    }

    func baseURLComponents() throws -> URLComponents {
        let raw = self.trimmedBaseURL
        guard !raw.isEmpty,
              !raw.unicodeScalars.contains(where: {
                  CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
              }),
              !raw.contains("\\"),
              let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = components.host?.trimmedNonEmpty,
              !host.contains("\\"),
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil
        else { throw AIAdvisorError.invalidBaseURL }
        if let port = components.port, !(1...65535).contains(port) {
            throw AIAdvisorError.invalidBaseURL
        }
        let encodedPath = components.percentEncodedPath
        let decodedPath = components.path
        let lowerEncodedPath = encodedPath.lowercased()
        guard !encodedPath.contains("\\"),
              !lowerEncodedPath.contains("%2e"),
              !lowerEncodedPath.contains("%5c"),
              !decodedPath.contains("\\"),
              !decodedPath.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == ".." || $0 == "." })
        else { throw AIAdvisorError.invalidBaseURL }
        return components
    }

    func resolvedBaseURL() throws -> URL {
        var components = try self.baseURLComponents()
        components.scheme = components.scheme?.lowercased()
        guard let url = components.url, url.host != nil else { throw AIAdvisorError.invalidBaseURL }
        return url
    }

    /// Stable Keychain account keyed by normalized (protocol, scheme, host, port, basePath).
    func keychainAccount() throws -> String {
        let components = try self.baseURLComponents()
        let scheme = components.scheme?.lowercased() ?? ""
        let host = Self.normalizedHost(components.host) ?? ""
        let defaultPort = scheme == "https" ? 443 : 80
        let port = components.port ?? defaultPort
        var path = components.percentEncodedPath
        while path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }
        if path == "/" { path = "" }
        return "\(self.providerProtocol.rawValue)|\(scheme)|\(host)|\(port)|\(path)"
    }

    private static func normalizedHost(_ rawHost: String?) -> String? {
        guard var host = rawHost?.trimmedNonEmpty?.lowercased() else { return nil }
        if host.hasPrefix("["), host.hasSuffix("]"), host.count > 2 {
            host = String(host.dropFirst().dropLast())
        }
        return host
    }

    /// Strict loopback check: localhost, IPv4 127.0.0.0/8 and IPv6 ::1 (including IPv4-mapped 127/8).
    var isLoopbackBaseURL: Bool {
        guard let components = try? self.baseURLComponents(),
              let host = Self.normalizedHost(components.host)
        else { return false }
        if host == "localhost" { return true }
        var ipv4 = in_addr()
        if inet_pton(AF_INET, host, &ipv4) == 1 {
            let bytes = withUnsafeBytes(of: &ipv4.s_addr) { Array($0) }
            return bytes.count == 4 && bytes[0] == 127
        }
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, host, &ipv6) == 1 {
            let bytes = withUnsafeBytes(of: &ipv6) { Array($0) }
            guard bytes.count == 16 else { return false }
            if bytes[0..<15].allSatisfy({ $0 == 0 }), bytes[15] == 1 { return true }
            // ::ffff:127.0.0.0/104
            return bytes[0..<10].allSatisfy({ $0 == 0 })
                && bytes[10] == 0xFF
                && bytes[11] == 0xFF
                && bytes[12] == 127
        }
        return false
    }

    var usesInsecureNonLoopbackHTTP: Bool {
        guard let components = try? self.baseURLComponents(),
              components.scheme?.lowercased() == "http"
        else { return false }
        return !self.isLoopbackBaseURL
    }

    var allowsEmptyAPIKey: Bool {
        self.providerProtocol == .openAICompatible && self.isLoopbackBaseURL
    }

    func validateEndpoint() throws {
        guard (try? self.resolvedBaseURL()) != nil else { throw AIAdvisorError.invalidBaseURL }
        if self.usesInsecureNonLoopbackHTTP {
            throw AIAdvisorError.insecureHTTPForbidden
        }
    }

    func isConfigured(apiKey: String) -> Bool {
        guard (try? self.validateEndpoint()) != nil, !self.trimmedModel.isEmpty else { return false }
        if self.providerProtocol.requiresAPIKey || !self.allowsEmptyAPIKey {
            return !apiKey.trimmed.isEmpty
        }
        return true
    }
}

protocol AIAdvisorAPIKeyStore: Sendable {
    func read(account: String) throws -> String
    func save(_ key: String, account: String) throws
    func delete(account: String) throws
}

enum AIAdvisorKeychainError: Error, Equatable, Sendable {
    case readFailed
    case writeFailed
    case deleteFailed
}

struct AIAdvisorKeychain: AIAdvisorAPIKeyStore {
    static let service = "io.github.gyc-12.MihoLens.aiadvisor"

    private func query(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
        ]
    }

    func read(account: String) throws -> String {
        var lookup = self.query(account: account)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var object: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &object)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess,
              let data = object as? Data,
              let key = String(data: data, encoding: .utf8)
        else { throw AIAdvisorKeychainError.readFailed }
        return key
    }

    func save(_ key: String, account: String) throws {
        let lookup = self.query(account: account)
        if key.isEmpty {
            try self.delete(account: account)
            return
        }
        let value = [kSecValueData as String: Data(key.utf8)]
        let status = SecItemUpdate(lookup as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var item = lookup.merging(value) { _, new in new }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw AIAdvisorKeychainError.writeFailed }
        } else if status != errSecSuccess {
            throw AIAdvisorKeychainError.writeFailed
        }
    }

    func delete(account: String) throws {
        let status = SecItemDelete(self.query(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AIAdvisorKeychainError.deleteFailed }
    }
}

struct AIAdvisorProxyEndpoint: Equatable, Sendable {
    enum Scheme: String, Equatable, Sendable {
        case http
        case socks5
    }

    let scheme: Scheme
    let host: String
    let port: Int
}

enum AIAdvisorError: Error, Equatable, Sendable {
    case invalidBaseURL
    case insecureHTTPForbidden
    case missingAPIKey
    case missingModel
    case activeProxyUnavailable
    case activeProxyRemoteUnsupported
    case unauthorized
    case forbidden
    case rateLimited(retryAfter: TimeInterval?)
    case httpStatus(Int, String)
    case responseTooLarge
    case responseTruncated
    case reasoningOnly
    case modelRefused
    case emptyResponse
    case networkTimeout
    case networkCannotConnect
    case proxyUnavailable
    case proxyAuthRequired
    case networkUnreachable
    case invalidResponse
    case modelListUnsupported
    case payloadEncodingFailed
    case cancelled

    var offersProxyRouteSwitch: Bool {
        switch self {
        case .networkTimeout, .networkCannotConnect, .networkUnreachable, .proxyUnavailable:
            true
        default:
            false
        }
    }

    func localizedMessage(language: AppLanguage) -> String {
        switch self {
        case .invalidBaseURL:
            return L10n.t("ui.ai_advisor.error.invalid_base_url", language: language)
        case .insecureHTTPForbidden:
            return L10n.t("ui.ai_advisor.error.insecure_http", language: language)
        case .missingAPIKey:
            return L10n.t("ui.ai_advisor.error.missing_key", language: language)
        case .missingModel:
            return L10n.t("ui.ai_advisor.error.missing_model", language: language)
        case .activeProxyUnavailable:
            return L10n.t("ui.ai_advisor.error.active_proxy_unavailable", language: language)
        case .activeProxyRemoteUnsupported:
            return L10n.t("ui.ai_advisor.error.active_proxy_remote_unsupported", language: language)
        case .unauthorized:
            return L10n.t("ui.ai_advisor.error.unauthorized", language: language)
        case .forbidden:
            return L10n.t("ui.ai_advisor.error.forbidden", language: language)
        case let .rateLimited(retryAfter):
            if let retryAfter {
                return L10n.t("ui.ai_advisor.error.rate_limited_retry", language: language, Int(ceil(retryAfter)))
            }
            return L10n.t("ui.ai_advisor.error.rate_limited", language: language)
        case let .httpStatus(status, _):
            return L10n.t("ui.ai_advisor.error.http_status", language: language, status)
        case .responseTooLarge:
            return L10n.t("ui.ai_advisor.error.response_too_large", language: language)
        case .responseTruncated:
            return L10n.t("ui.ai_advisor.error.response_truncated", language: language)
        case .reasoningOnly:
            return L10n.t("ui.ai_advisor.error.reasoning_only", language: language)
        case .modelRefused:
            return L10n.t("ui.ai_advisor.error.model_refused", language: language)
        case .emptyResponse:
            return L10n.t("ui.ai_advisor.error.empty_response", language: language)
        case .networkTimeout:
            return L10n.t("ui.ai_advisor.error.timeout", language: language)
        case .networkCannotConnect:
            return L10n.t("ui.ai_advisor.error.cannot_connect", language: language)
        case .proxyUnavailable:
            return L10n.t("ui.ai_advisor.error.proxy_unavailable", language: language)
        case .proxyAuthRequired:
            return L10n.t("ui.ai_advisor.error.proxy_auth", language: language)
        case .networkUnreachable:
            return L10n.t("ui.ai_advisor.error.unreachable", language: language)
        case .invalidResponse:
            return L10n.t("ui.ai_advisor.error.invalid_response", language: language)
        case .modelListUnsupported:
            return L10n.t("ui.ai_advisor.models_unsupported", language: language)
        case .payloadEncodingFailed:
            return L10n.t("ui.ai_advisor.error.payload_encoding", language: language)
        case .cancelled:
            return L10n.t("ui.ai_advisor.error.cancelled", language: language)
        }
    }
}

enum AIAdvisorRecommendationTier: String, Equatable, Sendable, CaseIterable {
    case recommended
    case candidate
    case avoid

    var titleKey: String {
        "ui.ai_advisor.tier.\(self.rawValue)"
    }
}

enum AIAdvisorRankingOrder {
    /// Encodes avoid entries above positive ranks so unranked valid nodes sort between candidates and avoid.
    static let avoidOffset = 1_000_000
}

struct AIAdvisorRankingItem: Equatable, Sendable, Identifiable {
    let code: String
    let nodeName: String
    let tier: AIAdvisorRecommendationTier
    let headline: String
    let highlights: [String]
    let cautions: [String]
    let detail: String

    var id: String { self.code }

    init(
        code: String,
        nodeName: String,
        tier: AIAdvisorRecommendationTier,
        headline: String,
        highlights: [String],
        cautions: [String],
        detail: String)
    {
        self.code = code
        self.nodeName = nodeName
        self.tier = tier
        self.headline = headline
        self.highlights = highlights
        self.cautions = cautions
        self.detail = detail
    }
}

struct AIAdvisorFallbackResult: Equatable, Sendable {
    let rawText: String
    let resolvedText: String
}

struct PostSwitchRouteVerificationKey: Hashable, Sendable {
    let group: String
    let nodeName: String
    let domain: String
}

struct AIAdvisorReport: Equatable, Sendable {
    var summary: String
    var dataGapSuggestion: String?
    var recommendedVerifyNodeNames: [String]
    var rankings: [AIAdvisorRankingItem]
    let scenario: AIAdvisorScenario
    let userHint: String
    let model: String
    let providerProtocol: AIAdvisorProtocol
    let createdAt: Date
    /// Stores the outgoing JSON only when it was redacted; unredacted payloads are never retained.
    var requestPayloadJSON: String?
    let isFallback: Bool
    let fallbackText: String?
    let validNodeCount: Int
    let failedNodeCount: Int
    let redacted: Bool
    let dataFingerprint: String
    let analysisContextFingerprint: String

    var recommendedRankings: [AIAdvisorRankingItem] {
        self.rankings.filter { $0.tier == .recommended }
    }

    var candidateRankings: [AIAdvisorRankingItem] {
        self.rankings.filter { $0.tier == .candidate }
    }

    var avoidRankings: [AIAdvisorRankingItem] {
        self.rankings.filter { $0.tier == .avoid }
    }

    func ranking(for nodeName: String) -> AIAdvisorRankingItem? {
        self.rankings.first { $0.nodeName == nodeName }
    }

    /// Positive AI-ranked tiers in normalized order: recommended first, then candidate (model order within each tier).
    var positiveRankings: [AIAdvisorRankingItem] {
        self.recommendedRankings + self.candidateRankings
    }

    /// 1-based positive AI rank for recommended/candidate nodes. Avoid, unranked, and failed nodes have no positive rank.
    var positiveRankMap: [String: Int] {
        var map: [String: Int] = [:]
        var rank = 1
        for item in self.positiveRankings where map[item.nodeName] == nil {
            map[item.nodeName] = rank
            rank += 1
        }
        return map
    }

    func positiveRank(for nodeName: String) -> Int? {
        self.positiveRankMap[nodeName]
    }

    func rankIndex(for nodeName: String) -> Int? {
        self.positiveRank(for: nodeName).map { $0 - 1 }
    }

    /// No fallback to avoid/candidate nodes: when every ranking is `avoid`, there is no clear pick.
    var preferredNodeNames: [String] {
        self.recommendedRankings.map(\.nodeName)
    }

    /// Deterministic AI ordering map used by the raw list sort option.
    /// Recommended/candidate entries preserve tier and model order; avoid entries are offset so the
    /// matrix can place unranked valid nodes between candidates and avoid.
    var rankingOrderMap: [String: Int] {
        var map: [String: Int] = [:]
        var positiveIndex = 0
        for item in self.positiveRankings where map[item.nodeName] == nil {
            map[item.nodeName] = positiveIndex
            positiveIndex += 1
        }
        for (avoidIndex, item) in self.avoidRankings.enumerated() where map[item.nodeName] == nil {
            map[item.nodeName] = AIAdvisorRankingOrder.avoidOffset + avoidIndex
        }
        return map
    }

    var retainedPayloadBytes: Int {
        self.requestPayloadJSON?.utf8.count ?? 0
    }
}

struct AIAdvisorRedactionMap: Equatable, Sendable {
    private(set) var codeToNodeName: [String: String] = [:]
    private(set) var nodeNameToCode: [String: String] = [:]
    private(set) var orderedCodes: [String] = []

    init(nodeNames: [String]) {
        for (index, name) in nodeNames.enumerated() {
            let code = Self.code(for: index + 1)
            self.codeToNodeName[code] = name
            if self.nodeNameToCode[name] == nil {
                self.nodeNameToCode[name] = code
            }
            self.orderedCodes.append(code)
        }
    }

    static func code(for index: Int) -> String {
        String(format: "N%02d", index)
    }

    func code(for nodeName: String) -> String? {
        self.nodeNameToCode[nodeName]
    }

    func nodeName(for code: String) -> String? {
        self.codeToNodeName[code]
    }

    /// Single-pass replacement so `N1` never matches `N10` and replaced names are not re-scanned.
    func resolveTokens(in text: String) -> String {
        guard !self.codeToNodeName.isEmpty, !text.isEmpty else { return text }
        guard let regex = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9])N0*(\d+)(?![0-9])"#) else { return text }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return text }
        var result = text
        for match in matches.reversed() {
            guard match.numberOfRanges >= 2 else { continue }
            let digits = nsText.substring(with: match.range(at: 1))
            guard let number = Int(digits), number >= 1 else { continue }
            let code = Self.code(for: number)
            guard let realName = self.codeToNodeName[code] else { continue }
            if let range = Range(match.range, in: result) {
                result.replaceSubrange(range, with: realName)
            }
        }
        return result
    }
}

struct AIAdvisorPayload: Equatable, Sendable {
    let jsonText: String
    let redactionMap: AIAdvisorRedactionMap
    /// Only valid node codes (N01…) may be ranked; failed-node codes (F01…) are never in this set.
    let rankingAllowedCodes: Set<String>
    let validNodeCount: Int
    let failedNodeCount: Int
    let redacted: Bool
    let scenario: AIAdvisorScenario
    let userHint: String
    let systemPrompt: String
    let userPrompt: String
    let dataFingerprint: String
    let analysisContextFingerprint: String
}

struct AIAdvisorPayloadPreview: Equatable, Sendable {
    let text: String
    let isRebuiltFromCurrentData: Bool
}

enum AIAdvisorPayloadPreviewResolver {
    /// Uses the stored redacted snapshot when available; otherwise marks the content as rebuilt from current data.
    /// Unredacted payloads are never stored, so they always resolve to a rebuilt preview.
    static func resolve(storedSnapshot: String?, rebuild: () throws -> String) -> AIAdvisorPayloadPreview {
        if let storedSnapshot, !storedSnapshot.isEmpty {
            return AIAdvisorPayloadPreview(text: storedSnapshot, isRebuiltFromCurrentData: false)
        }
        let rebuilt = (try? rebuild()) ?? ""
        return AIAdvisorPayloadPreview(text: rebuilt, isRebuiltFromCurrentData: true)
    }
}

struct AIAdvisorConnectionTestResult: Equatable, Sendable {
    let model: String
    let elapsedMs: Int
    let replyPreview: String
}

struct AIAdvisorVerificationStep: Equatable, Sendable {
    let target: BatchAIUnlockTarget
    let nodes: [String]
}

enum AIAdvisorTargetVerificationPlan {
    static let defaultTargets: Set<BatchAIUnlockTarget> = [.claude, .chatGPT]
    static let selectableTargets: [BatchAIUnlockTarget] = [.claude, .chatGPT, .geminiAndGoogle]
    static let orderedTargets: [BatchAIUnlockTarget] = [.claude, .chatGPT, .geminiAndGoogle, .googleLocation]

    static func buildPlan(
        nodes: [String],
        targets: Set<BatchAIUnlockTarget>,
        targetChecksByNode: [String: [BatchAIUnlockTarget: NodeTargetCheckRecord]]) -> [AIAdvisorVerificationStep]
    {
        self.orderedTargets.filter { targets.contains($0) }.compactMap { target in
            let needing = nodes.filter { (targetChecksByNode[$0] ?? [:])[target] == nil }
            return needing.isEmpty ? nil : AIAdvisorVerificationStep(target: target, nodes: needing)
        }
    }

    static func missingTargets(
        for nodeName: String,
        targets: [BatchAIUnlockTarget],
        targetChecksByNode: [String: [BatchAIUnlockTarget: NodeTargetCheckRecord]]) -> [BatchAIUnlockTarget]
    {
        let checks = targetChecksByNode[nodeName] ?? [:]
        return targets.filter { checks[$0] == nil }
    }

    static func hasUsableEvidence(_ outcome: BatchAIUnlockDetailedOutcome) -> Bool {
        let mainUsable = !Self.isTransportFailure(outcome.result)
        let googleUsable = outcome.googleLocation.map { !Self.isTransportFailure($0) } ?? false
        return mainUsable || googleUsable
    }

    static func shouldAutoReanalyze(usableEvidenceCount: Int, isCancelled: Bool, environmentValid: Bool) -> Bool {
        usableEvidenceCount > 0 && !isCancelled && environmentValid
    }

    private static func isTransportFailure(_ result: SiteCheckResult) -> Bool {
        switch result {
        case .timeout, .unreachable, .proxyUnavailable, .proxyAuthRequired, .controllerError:
            return true
        default:
            return false
        }
    }
}
