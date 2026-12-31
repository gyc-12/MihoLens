import Darwin
import Foundation

struct GeminiPage: Sendable {
    let url: URL
    let status: Int
    let contentType: String
    let html: String
    let cfMitigated: String?
    let retryAfter: String?

    init(
        url: URL,
        status: Int,
        contentType: String,
        html: String,
        cfMitigated: String? = nil,
        retryAfter: String? = nil)
    {
        self.url = url
        self.status = status
        self.contentType = contentType
        self.html = html
        self.cfMitigated = cfMitigated
        self.retryAfter = retryAfter
    }

    var isHTML: Bool {
        contentType.lowercased().components(separatedBy: ";").first?.trimmed == "text/html"
    }

    var visibleText: String {
        html.replacingOccurrences(of: #"(?is)<!--.*?-->|<(script|style|template)\b[^>]*>.*?</\1\s*>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)&(?:apos|rsquo|#39|#x27|#8217);|’"#, with: "'", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    var isCloudflareChallengeHeader: Bool {
        cfMitigated?.localizedCaseInsensitiveContains("challenge") == true
    }

    var retryAfterSeconds: TimeInterval? {
        guard let raw = retryAfter?.trimmedNonEmpty else { return nil }
        if let seconds = TimeInterval(raw), seconds.isFinite, seconds >= 0 {
            return seconds
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEEE, dd-MMM-yy HH:mm:ss zzz", "EEE MMM d HH:mm:ss yyyy"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) {
                return max(0, date.timeIntervalSinceNow)
            }
        }
        return nil
    }

    var accessIssue: RegionCheckIssue? {
        switch url.host?.lowercased() {
        case "accounts.google.com": return .login
        case "consent.google.com", "consent.youtube.com": return .verification
        default: break
        }
        if status == 429 || url.path == "/sorry" || url.path.hasPrefix("/sorry/") { return .verification }
        if isCloudflareChallengeHeader { return .challenge }
        return nil
    }

    var regionResult: SiteCheckResult {
        if let accessIssue { return .unconfirmed(accessIssue) }
        guard url.scheme == "https", url.host?.lowercased() == "gemini.google.com" else { return .unconfirmed(.unexpectedPage) }
        if status != 200 && (![403, 451].contains(status) || !isHTML || html.isEmpty) {
            return .unconfirmed(.httpStatus(status))
        }
        guard isHTML else { return .unconfirmed(.nonHTML) }
        guard !html.isEmpty else { return .unconfirmed(.invalidResponse) }
        let text = self.visibleText
        let bootstrap = html.replacingOccurrences(of: #"\""#, with: "\"")
        let regionPattern = #/,\s*2\s*,\s*1\s*,\s*200\s*,\s*"([A-Z]{3})"/#
        let regions = Set(bootstrap.matches(of: regionPattern).map { String($0.output.1) })
        let region = regions.count == 1 ? regions.first(where: { !["ZZZ", "XXX", "UNK"].contains($0) }) : nil
        let denial = #"(?i)Gemini\s*(?:(?:currently\s+)?is(?:n't| (?:currently )?not)\s+(?:(?:currently|yet)\s+)?(?:supported|available)\s+in\s+your\s+(?:country|region|location)|(?:目前|暂时?|暫時?|尚|当前|當前)?\s*(?:不支持|不支援|不適用於|不适用于)\s*(?:你|您)(?:所在)?的?(?:国家|國家|地区|地區))"#
        if text.range(of: denial, options: .regularExpression) != nil { return .regionRestricted(region) }
        let allowedPath = ["", "/", "/app", "/app/"].contains(url.path)
            || url.path.range(of: #"^/u/\d+/app/?$"#, options: .regularExpression) != nil
        if text.trimmed == "Sign in to Google" || ["Sign in - Google Accounts", "Sign in – Google Accounts"].contains(where: text.localizedCaseInsensitiveContains) {
            return .unconfirmed(.login)
        }
        let interstitials = ["unusual traffic", "verify you are human", "before you continue to Google", "not a robot", "异常流量", "人机验证"]
        if interstitials.contains(where: text.localizedCaseInsensitiveContains) { return .unconfirmed(.verification) }
        guard status == 200 else { return .unconfirmed(.httpStatus(status)) }
        guard allowedPath else { return .unconfirmed(.unexpectedPage) }
        if let region, ["CHN", "RUS", "BLR", "CUB", "IRN", "PRK", "SYR", "HKG", "MAC"].contains(region) { return .regionRestricted(region) }
        let flagPattern = #/(?:\b(?:45631641|45617354)\s*,\s*null\s*,\s*|"(?:45631641|45617354)"\s*:\s*)(true|false)\b/#
        let flags = Set(bootstrap.matches(of: flagPattern).map { String($0.output.1) })
        guard regions.count <= 1, flags.count <= 1, bootstrap.range(of: denial, options: .regularExpression) == nil else {
            return .unconfirmed(.conflicting)
        }
        if flags.contains("false") { return .unconfirmed(.flagOff(region)) }
        guard let region else { return .unconfirmed(.missingRegion) }
        guard flags.contains("true") else { return .unconfirmed(.missingFlag(region)) }
        return .regionSupported(region)
    }
}

enum CloudflareTraceParser {
    private static func isValidTrace(_ trace: GeminiPage?, expectedHostSuffix: String?) -> Bool {
        guard let trace, trace.status == 200, !trace.isHTML else { return false }
        if let expectedHostSuffix {
            guard trace.url.scheme == "https",
                  let host = trace.url.host?.lowercased(),
                  host == expectedHostSuffix || host.hasSuffix("." + expectedHostSuffix)
            else { return false }
        }
        return true
    }

    static func location(from trace: GeminiPage?, expectedHostSuffix: String? = nil) -> String? {
        guard self.isValidTrace(trace, expectedHostSuffix: expectedHostSuffix), let trace else { return nil }
        for line in trace.html.components(separatedBy: .newlines) where line.hasPrefix("loc=") {
            let code = String(line.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if code.count == 2, code.allSatisfy(\.isASCII), code.allSatisfy(\.isLetter), code != "XX" {
                return code
            }
        }
        return nil
    }

    static func ip(from trace: GeminiPage?, expectedHostSuffix: String? = nil) -> String? {
        guard self.isValidTrace(trace, expectedHostSuffix: expectedHostSuffix), let trace else { return nil }
        for line in trace.html.components(separatedBy: .newlines) where line.hasPrefix("ip=") {
            let raw = String(line.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            if let canonical = BatchIPQualityProbe.canonicalIP(raw) {
                return canonical
            }
        }
        return nil
    }

    static func looksLikeChallenge(_ page: GeminiPage) -> Bool {
        if page.isCloudflareChallengeHeader { return true }
        let lower = page.html.lowercased()
        let markers = [
            "just a moment",
            "verify you are human",
            "cf-mitigated",
            "attention required",
            "enable javascript and cookies",
            "challenge-platform",
            "__cf_chl_",
        ]
        return markers.contains(where: lower.contains)
    }
}

struct ChatGPTRegionEvaluation: Sendable {
    let trace: GeminiPage?
    let page: GeminiPage

    static let blockedRegions: Set<String> = ["CN", "HK", "MO", "RU", "BY", "IR", "KP", "SY", "CU"]

    var traceLocation: String? {
        CloudflareTraceParser.location(from: trace, expectedHostSuffix: "chatgpt.com")
    }

    var traceIP: String? {
        CloudflareTraceParser.ip(from: trace, expectedHostSuffix: "chatgpt.com")
    }

    var regionResult: SiteCheckResult {
        let loc = traceLocation
        let mediaType = page.contentType.lowercased().components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces)
        // Prioritize explicit HTTP status & Cloudflare challenge headers over body text inspection.
        if page.status == 429 { return .unconfirmed(.rateLimited) }
        if page.isCloudflareChallengeHeader { return .unconfirmed(.challenge) }
        let visible = page.visibleText
        let lower = page.html.lowercased()
        let denial = #"(?i)(?:unsupported_country|openai(?:'s|’s)?\s+services\s+are\s+not\s+available\s+in\s+your\s+country|chatgpt\s+is\s+(?:currently\s+)?not\s+available\s+in\s+your\s+(?:country|region))"#
        if visible.range(of: denial, options: .regularExpression) != nil
            || page.html.range(of: #""error_code"\s*:\s*"unsupported_country""#, options: .regularExpression) != nil
        {
            return .regionRestricted(loc)
        }
        if CloudflareTraceParser.looksLikeChallenge(page) { return .unconfirmed(.challenge) }
        if page.status == 403 || page.status == 451 {
            return .unconfirmed(.accessDenied)
        }
        if let loc, Self.blockedRegions.contains(loc) { return .regionRestricted(loc) }
        guard page.url.scheme == "https",
              let host = page.url.host?.lowercased(), host == "chatgpt.com" || host.hasSuffix(".chatgpt.com"),
              page.status == 200, mediaType == "text/html" else { return .indeterminate }
        guard lower.contains("chatgpt"), let loc else { return .indeterminate }
        return .regionSupported(loc)
    }
}

struct GoogleLocationEvaluation: Sendable {
    let page: GeminiPage

    var regionResult: SiteCheckResult {
        let host = page.url.host?.lowercased() ?? ""
        guard page.url.scheme == "https" else { return .unconfirmed(.unexpectedPage) }
        if host == "google.cn" || host.hasSuffix(".google.cn") {
            return .regionRestricted("CN")
        }
        if page.status == 429 { return .unconfirmed(.rateLimited) }
        if let issue = page.accessIssue { return .unconfirmed(issue) }
        guard ["youtube.com", "www.youtube.com", "m.youtube.com"].contains(host) else { return .unconfirmed(.unexpectedPage) }
        guard page.status == 200 else { return .unconfirmed(.httpStatus(page.status)) }
        guard page.isHTML else { return .unconfirmed(.nonHTML) }
        let interstitials = [
            "unusual traffic",
            "verify you are human",
            "before you continue to youtube",
            "before you continue to google",
        ]
        let lower = page.html.lowercased()
        if interstitials.contains(where: lower.contains) {
            return .unconfirmed(.verification)
        }
        let data = page.html.replacingOccurrences(of: #"\""#, with: "\"")
        let primary = #/"(?:INNERTUBE_CONTEXT_GL|contentRegion)"\s*:\s*"([a-zA-Z]{2})"/#
        let alternate = #/"(?:gl|countryCode)"\s*:\s*"([a-zA-Z]{2})"/#
        for pattern in [primary, alternate] {
            let regions = Set(data.matches(of: pattern).map { $0.output.1.uppercased() })
            guard regions.count <= 1 else { return .unconfirmed(.conflicting) }
            guard let region = regions.first else { continue }
            guard !["ZZ", "XX", "UN"].contains(region) else { return .unconfirmed(.missingRegion) }
            return region == "CN" ? .regionRestricted("CN") : .regionSupported(region)
        }
        // Only treat explicit redirect/canonical targets whose parsed URL host is google.cn as CN.
        let redirectURLPattern = #/(?i)(?:location\.href|window\.location|http-equiv=["']refresh["']|rel=["']canonical["'])[^>\n]{0,120}(https?://[^\s"'<>]+)/#
        for match in page.html.matches(of: redirectURLPattern) {
            if let targetHost = URL(string: String(match.output.1))?.host?.lowercased(),
               targetHost == "google.cn" || targetHost.hasSuffix(".google.cn")
            {
                return .regionRestricted("CN")
            }
        }
        return .unconfirmed(.missingRegion)
    }
}

enum GeminiRegionProbe {
    static let url = "https://gemini.google.com/app"
    private static let homepage = "https://gemini.google.com/"
    static let googleLocationURL = "https://www.youtube.com/premium"
    private static let youtubeHomepage = "https://www.youtube.com/"
    static let chatGPTURL = "https://chatgpt.com/"
    static let chatGPTTraceURL = "https://chatgpt.com/cdn-cgi/trace"
    static let metaSentinel = "\n__MIHOLENS_CURL_META__\n"
    private static let youtubeConsentCookie =
        "CONSENT=YES+cb.20220301-11-p0.en+FX+700; SOCS=CAISNQgDEitib3FfaWRlbnRpdHlmcm9udGVuZHVpc2VydmVyXzIwMjMwODI5LjA3X3AxGgJlbiADGgYIgJnPpwY"
    private static let byteLimit = 8 * 1024 * 1024
    private static let pageMaxTimeSeconds = 15
    private static let hardTimeoutGraceSeconds = 5

    static func check(client: any MihomoAPITransporting, host: String?,
                      fetch: @Sendable (URL, String) async throws -> GeminiPage = fetchPage) async -> SiteCheckResult {
        let config: ConfigSnapshot
        do { config = try await client.request(.getConfigs) } catch { return .controllerError }
        guard let proxy = proxyURL(host: host, config: config) else { return .proxyUnavailable }
        return await check(proxy: proxy, fetch: fetch)
    }

    static func check(proxy: URL,
                      fetch: @Sendable (URL, String) async throws -> GeminiPage = fetchPage) async -> SiteCheckResult {
        do {
            let entry = try await fetch(proxy, url)
            let result = entry.regionResult
            switch result {
            case .unconfirmed(.login), .unconfirmed(.missingRegion), .unconfirmed(.missingFlag): break
            default: return result
            }
            guard entry.url.absoluteString != homepage else { return result }
            try Task.checkCancellation()
            guard let publicPage = try? await fetch(proxy, homepage) else { return result }
            let second = publicPage.regionResult
            if case .regionRestricted = second { return second }
            guard result != .unconfirmed(.login), case let .regionSupported(code) = second else { return result }
            if case let .unconfirmed(.missingFlag(firstCode)) = result, firstCode != code {
                return .unconfirmed(.conflicting)
            }
            return second
        }
        catch { return failure(for: error) }
    }

    static func checkGoogleLocation(proxy: URL,
                                  fetch: @Sendable (URL, String) async throws -> GeminiPage = fetchPage) async -> SiteCheckResult {
        do {
            let page = try await fetch(proxy, googleLocationURL)
            let result = GoogleLocationEvaluation(page: page).regionResult
            guard result == .unconfirmed(.missingRegion), page.url.absoluteString != youtubeHomepage else { return result }
            try Task.checkCancellation()
            guard let fallback = try? await fetch(proxy, youtubeHomepage) else { return result }
            return GoogleLocationEvaluation(page: fallback).regionResult
        }
        catch { return failure(for: error) }
    }

    private static func failure(for error: Error) -> SiteCheckResult {
        switch error {
        case URLError.timedOut: .timeout
        case URLError.cannotConnectToHost: .proxyUnavailable
        case URLError.userAuthenticationRequired: .proxyAuthRequired
        case URLError.httpTooManyRedirects: .unconfirmed(.redirectLimit)
        case URLError.dataLengthExceedsMaximum: .unconfirmed(.responseTooLarge)
        case URLError.cannotParseResponse: .unconfirmed(.invalidResponse)
        default: .unreachable
        }
    }

    static func checkChatGPT(client: any MihomoAPITransporting, host: String?,
                             fetch: @Sendable (URL, String) async throws -> GeminiPage = fetchPage) async -> SiteCheckResult {
        let config: ConfigSnapshot
        do { config = try await client.request(.getConfigs) } catch { return .controllerError }
        guard let proxy = proxyURL(host: host, config: config) else { return .proxyUnavailable }
        return await checkChatGPT(proxy: proxy, fetch: fetch)
    }

    static func checkChatGPT(proxy: URL,
                             fetch: @Sendable (URL, String) async throws -> GeminiPage = fetchPage) async -> SiteCheckResult {
        await checkChatGPTWithObservation(proxy: proxy, fetch: fetch).result
    }

    static func checkChatGPTWithObservation(
        proxy: URL,
        fetch: @Sendable (URL, String) async throws -> GeminiPage = fetchPage) async -> (result: SiteCheckResult, observedIP: String?)
    {
        let trace = try? await fetch(proxy, chatGPTTraceURL)
        let observedIP = CloudflareTraceParser.ip(from: trace, expectedHostSuffix: "chatgpt.com")
        do {
            try Task.checkCancellation()
            let page = try await fetch(proxy, chatGPTURL)
            let evaluation = ChatGPTRegionEvaluation(trace: trace, page: page)
            return (evaluation.regionResult, observedIP)
        }
        catch URLError.timedOut { return (.timeout, observedIP) }
        catch URLError.cannotConnectToHost { return (.proxyUnavailable, observedIP) }
        catch URLError.userAuthenticationRequired { return (.proxyAuthRequired, observedIP) }
        catch URLError.cannotParseResponse, URLError.httpTooManyRedirects, URLError.dataLengthExceedsMaximum {
            return (.indeterminate, observedIP)
        }
        catch { return (.unreachable, observedIP) }
    }

    static func proxyURL(host: String?, config: ConfigSnapshot) -> URL? {
        guard let rawHost = host?.trimmingCharacters(in: .whitespacesAndNewlines), !rawHost.isEmpty else { return nil }
        let normalizedHost: String = switch rawHost {
        case "0.0.0.0": "127.0.0.1"
        case "::", "[::]": "::1"
        default: rawHost
        }
        let candidates = [("http", config.mixedPort), ("http", config.port), ("socks5h", config.socksPort)]
        for (scheme, port) in candidates {
            guard let port, (1...65535).contains(port) else { continue }
            var components = URLComponents()
            components.scheme = scheme
            components.host = normalizedHost.contains(":") && !normalizedHost.hasPrefix("[") ? "[\(normalizedHost)]" : normalizedHost
            components.port = port
            return components.url
        }
        return nil
    }

    static func curlArguments(proxy: URL, target: String) -> [String] {
        self.curlArguments(
            proxy: proxy,
            target: target,
            accept: "text/html,text/plain",
            maxTime: self.pageMaxTimeSeconds,
            maxBytes: self.byteLimit)
    }

    static func curlArguments(proxy: URL, target: String, accept: String, maxTime: Int, maxBytes: Int) -> [String] {
        var arguments = ["--disable", "--silent", "--proxy", proxy.absoluteString, "--noproxy", "", "--globoff",
            "--proto", "=https", "--proto-redir", "=https", "--location", "--max-redirs", "8", "--connect-timeout", "5",
            "--max-time", String(max(1, maxTime)), "--max-filesize", String(maxBytes),
            "--header", "Accept-Language: en-US,en;q=0.9", "--header", "Accept: \(accept)",
            "--user-agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"]
        let targetHost = URL(string: target)?.host?.lowercased() ?? ""
        if targetHost == "gemini.google.com" {
            arguments += ["--cookie", ""]
        } else if targetHost == "youtube.com" || targetHost.hasSuffix(".youtube.com") {
            arguments += ["--header", "Cookie: \(youtubeConsentCookie)"]
        }
        arguments += [
            "--write-out",
            "\(self.metaSentinel)%{response_code}\n%{content_type}\n%{url_effective}\n%{http_connect}\n%header{cf-mitigated}\n%header{retry-after}",
            target,
        ]
        return arguments
    }

    static func fetchPage(proxy: URL, target: String) async throws -> GeminiPage {
        try await self.runCurl(
            arguments: self.curlArguments(proxy: proxy, target: target),
            maxBytes: self.byteLimit,
            hardTimeout: .seconds(self.pageMaxTimeSeconds + self.hardTimeoutGraceSeconds))
    }

    static func fetchJSON(proxy: URL, target: String, maxTime: Int = 10) async throws -> GeminiPage {
        let limit = 256 * 1024
        let boundedMaxTime = max(1, maxTime)
        let args = self.curlArguments(
            proxy: proxy,
            target: target,
            accept: "application/json,text/plain",
            maxTime: boundedMaxTime,
            maxBytes: limit)
        return try await self.runCurl(
            arguments: args,
            maxBytes: limit,
            hardTimeout: .seconds(boundedMaxTime + Self.hardTimeoutGraceSeconds))
    }

    private static func runCurl(arguments: [String], maxBytes: Int, hardTimeout: Duration) async throws -> GeminiPage {
        let result = try await self.captureProcess(
            executableURL: URL(fileURLWithPath: "/usr/bin/curl"),
            arguments: arguments,
            maxBytes: maxBytes,
            hardTimeout: hardTimeout)
        return try self.parseResponse(result.data, exitStatus: result.exitStatus, maxBytes: maxBytes)
    }

    /// Runs a bounded local subprocess without ever blocking on `waitUntilExit` or a synchronous pipe read.
    /// Termination and pipe EOF may arrive in either order; each reports to one thread-safe completion state,
    /// while an independent hard timeout and task cancellation can resume the caller even if termination
    /// notification never arrives. The child is only ever terminated through its own `Process` handle.
    static func captureProcess(
        executableURL: URL,
        arguments: [String],
        maxBytes: Int,
        hardTimeout: Duration,
        terminationNotificationEnabled: Bool = true) async throws -> GeminiProcessOutput
    {
        try Task.checkCancellation()
        let state = CurlProcessState(
            executableURL: executableURL,
            arguments: arguments,
            maxBytes: maxBytes,
            hardTimeout: hardTimeout,
            terminationNotificationEnabled: terminationNotificationEnabled)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.start(continuation: continuation)
            }
        } onCancel: {
            state.cancel()
        }
    }

    private static func cleanHeaderValue(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmedNonEmpty else { return nil }
        if trimmed.hasPrefix("%header{") || trimmed.hasPrefix("%{") { return nil }
        return trimmed
    }

    static func parseResponse(_ output: Data, exitStatus: Int32, maxBytes: Int = byteLimit) throws -> GeminiPage {
        let sentinelBytes = Data(self.metaSentinel.utf8)

        if let sentinelRange = output.range(of: sentinelBytes, options: .backwards) {
            let metaText = String(decoding: output[sentinelRange.upperBound...], as: UTF8.self)
            let lines = metaText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            if (4...6).contains(lines.count) {
                let connectRaw = lines[3]
                if connectRaw == "407" || lines[0] == "407" {
                    throw URLError(.userAuthenticationRequired)
                }
                try self.validateExitStatus(exitStatus)
                if let status = Int(lines[0]), (100...599).contains(status),
                   let finalURL = URL(string: lines[2]), finalURL.host != nil
                {
                    let bodyBytes = output[..<sentinelRange.lowerBound]
                    guard bodyBytes.count <= maxBytes else { throw URLError(.dataLengthExceedsMaximum) }
                    let cfMitigated = lines.count > 4 ? self.cleanHeaderValue(lines[4]) : nil
                    let retryAfter = lines.count > 5 ? self.cleanHeaderValue(lines[5]) : nil
                    return GeminiPage(
                        url: finalURL,
                        status: status,
                        contentType: lines[1],
                        html: String(decoding: bodyBytes, as: UTF8.self),
                        cfMitigated: cfMitigated,
                        retryAfter: retryAfter)
                }
            }
        }

        // Backward-compatible fallback for legacy 4-field trailing metadata format.
        var bytes = output
        let fields = (0..<4).compactMap { _ -> String? in
            guard let separator = bytes.lastIndex(of: 10) else { return nil }
            let field = String(decoding: bytes.suffix(from: separator + 1), as: UTF8.self)
            bytes = bytes.prefix(upTo: separator)
            return field
        }
        if fields.first == "407" || (fields.count == 4 && fields[3] == "407") {
            throw URLError(.userAuthenticationRequired)
        }
        try self.validateExitStatus(exitStatus)
        guard bytes.count <= maxBytes else { throw URLError(.dataLengthExceedsMaximum) }
        guard fields.count == 4, let finalURL = URL(string: fields[1]), finalURL.host != nil,
              let status = Int(fields[3]), (100...599).contains(status)
        else {
            throw URLError(.cannotParseResponse)
        }
        return GeminiPage(
            url: finalURL,
            status: status,
            contentType: fields[2],
            html: String(decoding: bytes, as: UTF8.self))
    }

    private static func validateExitStatus(_ exitStatus: Int32) throws {
        switch exitStatus {
        case 0: break
        case 5, 7: throw URLError(.cannotConnectToHost)
        case 28: throw URLError(.timedOut)
        case 47: throw URLError(.httpTooManyRedirects)
        case 63: throw URLError(.dataLengthExceedsMaximum)
        default: throw URLError(.networkConnectionLost)
        }
    }
}

struct GeminiProcessOutput: Sendable {
    let data: Data
    let exitStatus: Int32
}

/// Thread-safe one-shot completion coordinator for `GeminiRegionProbe.captureProcess`.
/// The read source and termination handler report independently; an independent timeout task and
/// cancellation handler can complete the continuation even when either notification is lost.
private final class CurlProcessState: @unchecked Sendable {
    private struct CompletionPlan {
        enum Output {
            case failure(Error)
            case completed(data: Data, exitStatus: Int32)
        }

        let continuation: CheckedContinuation<GeminiProcessOutput, Error>?
        let output: Output
        let process: Process?
        let terminateProcess: Bool
        let clearTerminationHandler: Bool
        let readSource: DispatchSourceRead?
        let readHandle: FileHandle?
        let writeHandle: FileHandle?
        let timeoutTask: Task<Void, Never>?
    }

    private let executableURL: URL
    private let arguments: [String]
    private let overflowLimit: Int
    private let hardTimeout: Duration
    private let terminationNotificationEnabled: Bool
    private let readQueue = DispatchQueue(label: "io.github.gyc-12.MihoLens.curl-read", qos: .utility)
    private let lock = NSLock()

    private var continuation: CheckedContinuation<GeminiProcessOutput, Error>?
    private var pendingResult: Result<GeminiProcessOutput, Error>?
    private var finished = false
    private var cancelRequested = false
    private var process: Process?
    private var readSource: DispatchSourceRead?
    private var readHandle: FileHandle?
    private var writeHandle: FileHandle?
    private var timeoutTask: Task<Void, Never>?
    private var buffer = Data()
    private var reachedEOF = false
    private var exitStatus: Int32?
    private var terminationObserved = false

    init(
        executableURL: URL,
        arguments: [String],
        maxBytes: Int,
        hardTimeout: Duration,
        terminationNotificationEnabled: Bool)
    {
        self.executableURL = executableURL
        self.arguments = arguments
        self.overflowLimit = maxBytes + 8192
        self.hardTimeout = hardTimeout
        self.terminationNotificationEnabled = terminationNotificationEnabled
    }

    func start(continuation: CheckedContinuation<GeminiProcessOutput, Error>) {
        self.lock.lock()
        if self.finished {
            let result = self.pendingResult ?? .failure(CancellationError())
            self.lock.unlock()
            continuation.resume(with: result)
            return
        }
        if self.cancelRequested {
            self.finished = true
            self.lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        self.lock.unlock()
        self.launchProcess()
    }

    func cancel() {
        var plan: CompletionPlan?
        self.lock.lock()
        self.cancelRequested = true
        if !self.finished {
            let terminated = self.terminationObserved
            plan = self.detachLocked(
                output: .failure(CancellationError()),
                terminateProcess: !terminated,
                clearTerminationHandler: !terminated)
            self.buffer = Data()
        }
        self.lock.unlock()
        if let plan { self.execute(plan) }
    }

    private func launchProcess() {
        let process = Process()
        let output = Pipe()
        process.executableURL = self.executableURL
        process.arguments = self.arguments
        process.environment = ["LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        if self.terminationNotificationEnabled {
            process.terminationHandler = { [weak self] terminatedProcess in
                self?.processTerminated(exitStatus: terminatedProcess.terminationStatus)
            }
        }

        let readHandle = output.fileHandleForReading
        let writeHandle = output.fileHandleForWriting
        let timeout = self.hardTimeout

        self.lock.lock()
        guard !self.finished, !self.cancelRequested else {
            self.lock.unlock()
            try? readHandle.close()
            try? writeHandle.close()
            return
        }
        self.process = process
        do {
            try process.run()
        } catch {
            let plan = self.detachLocked(
                output: .failure(error),
                terminateProcess: false,
                clearTerminationHandler: true)
            self.lock.unlock()
            try? readHandle.close()
            try? writeHandle.close()
            self.execute(plan)
            return
        }

        // The child inherited its own write end; close the parent's copy so EOF can be observed.
        try? writeHandle.close()
        self.writeHandle = nil

        let descriptor = readHandle.fileDescriptor
        let flags = fcntl(descriptor, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: self.readQueue)
        source.setEventHandler { [weak self] in
            self?.readAvailable(fileDescriptor: descriptor)
        }
        source.setCancelHandler {
            try? readHandle.close()
        }
        self.readHandle = readHandle
        self.readSource = source
        source.resume()

        let timeoutTask = Task { [weak self] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            self?.hardTimeoutFired()
        }
        self.timeoutTask = timeoutTask
        self.lock.unlock()
    }

    private func readAvailable(fileDescriptor descriptor: Int32) {
        let snapshot = self.lock.withLock { (finished: self.finished, eof: self.reachedEOF, buffered: self.buffer.count) }
        guard !snapshot.finished, !snapshot.eof else { return }

        let budget = max(0, self.overflowLimit - snapshot.buffered) + 1
        var chunk = [UInt8](repeating: 0, count: 65536)
        var data = Data()
        var reachedEOF = false
        var failure: Error?
        var remaining = budget

        while remaining > 0 {
            let capacity = min(chunk.count, remaining)
            let count = chunk.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(descriptor, base, capacity)
            }
            if count > 0 {
                data.append(contentsOf: chunk[0..<count])
                remaining -= count
                if data.count >= budget { break }
            } else if count == 0 {
                reachedEOF = true
                break
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                break
            } else {
                failure = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                break
            }
        }

        if let failure {
            self.fail(failure)
        } else if !data.isEmpty || reachedEOF {
            self.record(data: data, eof: reachedEOF)
        }
    }

    private func record(data: Data, eof: Bool) {
        var plan: CompletionPlan?
        var sourceToCancel: DispatchSourceRead?
        self.lock.lock()
        guard !self.finished, !self.reachedEOF else {
            self.lock.unlock()
            return
        }

        if !data.isEmpty {
            guard self.buffer.count + data.count <= self.overflowLimit else {
                let terminated = self.terminationObserved
                plan = self.detachLocked(
                    output: .failure(URLError(.dataLengthExceedsMaximum)),
                    terminateProcess: !terminated,
                    clearTerminationHandler: !terminated)
                self.buffer = Data()
                self.lock.unlock()
                if let plan { self.execute(plan) }
                return
            }
            self.buffer.append(data)
        }

        if eof {
            self.reachedEOF = true
            sourceToCancel = self.readSource
            self.readSource = nil
            // The source cancel handler closes the read handle exactly once.
            self.readHandle = nil
            if let exitStatus = self.exitStatus {
                plan = self.detachLocked(
                    output: .completed(data: self.buffer, exitStatus: exitStatus),
                    terminateProcess: false,
                    clearTerminationHandler: false)
                self.buffer = Data()
            }
        }
        self.lock.unlock()

        sourceToCancel?.cancel()
        if let plan { self.execute(plan) }
    }

    private func processTerminated(exitStatus: Int32) {
        var plan: CompletionPlan?
        self.lock.lock()
        if self.finished || self.terminationObserved {
            self.lock.unlock()
            return
        }
        self.terminationObserved = true
        self.exitStatus = exitStatus
        if self.reachedEOF {
            plan = self.detachLocked(
                output: .completed(data: self.buffer, exitStatus: exitStatus),
                terminateProcess: false,
                clearTerminationHandler: false)
            self.buffer = Data()
        }
        self.lock.unlock()
        if let plan { self.execute(plan) }
    }

    private func hardTimeoutFired() {
        self.fail(URLError(.timedOut))
    }

    private func fail(_ error: Error) {
        var plan: CompletionPlan?
        self.lock.lock()
        if !self.finished {
            let terminated = self.terminationObserved
            plan = self.detachLocked(
                output: .failure(error),
                terminateProcess: !terminated,
                clearTerminationHandler: !terminated)
            self.buffer = Data()
        }
        self.lock.unlock()
        if let plan { self.execute(plan) }
    }

    private func detachLocked(
        output: CompletionPlan.Output,
        terminateProcess: Bool,
        clearTerminationHandler: Bool) -> CompletionPlan
    {
        self.finished = true
        let continuation = self.continuation
        self.continuation = nil
        if continuation == nil {
            switch output {
            case let .failure(error):
                self.pendingResult = .failure(error)
            case let .completed(data, exitStatus):
                self.pendingResult = .success(GeminiProcessOutput(data: data, exitStatus: exitStatus))
            }
        }
        let process = self.process
        self.process = nil
        let source = self.readSource
        self.readSource = nil
        let readHandle = self.readHandle
        self.readHandle = nil
        let writeHandle = self.writeHandle
        self.writeHandle = nil
        let timeoutTask = self.timeoutTask
        self.timeoutTask = nil
        return CompletionPlan(
            continuation: continuation,
            output: output,
            process: process,
            terminateProcess: terminateProcess,
            clearTerminationHandler: clearTerminationHandler,
            readSource: source,
            readHandle: source == nil ? readHandle : nil,
            writeHandle: writeHandle,
            timeoutTask: timeoutTask)
    }

    private func execute(_ plan: CompletionPlan) {
        plan.timeoutTask?.cancel()
        if let process = plan.process {
            if plan.clearTerminationHandler {
                process.terminationHandler = nil
            }
            if plan.terminateProcess, process.isRunning {
                process.terminate()
            }
        }
        if let source = plan.readSource {
            source.cancel()
        } else if let readHandle = plan.readHandle {
            try? readHandle.close()
        }
        if let writeHandle = plan.writeHandle {
            try? writeHandle.close()
        }

        let result: Result<GeminiProcessOutput, Error>
        switch plan.output {
        case let .failure(error):
            result = .failure(error)
        case let .completed(data, exitStatus):
            result = .success(GeminiProcessOutput(data: data, exitStatus: exitStatus))
        }
        plan.continuation?.resume(with: result)
    }
}
