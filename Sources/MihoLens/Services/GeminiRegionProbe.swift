import Foundation

struct GeminiPage: Sendable {
    let url: URL
    let status: Int
    let contentType: String
    let html: String

    var isHTML: Bool {
        contentType.lowercased().components(separatedBy: ";").first?.trimmed == "text/html"
    }

    var accessIssue: RegionCheckIssue? {
        switch url.host?.lowercased() {
        case "accounts.google.com": return .login
        case "consent.google.com", "consent.youtube.com": return .verification
        default: break
        }
        if status == 429 || url.path == "/sorry" || url.path.hasPrefix("/sorry/") { return .verification }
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
        let text = html.replacingOccurrences(of: #"(?is)<!--.*?-->|<(script|style|template)\b[^>]*>.*?</\1\s*>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)&(?:apos|rsquo|#39|#x27|#8217);|’"#, with: "'", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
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

struct ChatGPTRegionEvaluation: Sendable {
    let trace: GeminiPage?
    let page: GeminiPage

    static let blockedRegions: Set<String> = ["CN", "HK", "MO", "RU", "BY", "IR", "KP", "SY", "CU"]

    var traceLocation: String? {
        guard let trace, trace.status == 200 else { return nil }
        for line in trace.html.components(separatedBy: .newlines) where line.hasPrefix("loc=") {
            let code = String(line.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if code.count == 2, code.allSatisfy(\.isASCII), code.allSatisfy(\.isLetter), code != "XX" {
                return code
            }
        }
        return nil
    }

    var regionResult: SiteCheckResult {
        let loc = traceLocation
        let mediaType = page.contentType.lowercased().components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces)
        let lower = page.html.lowercased()
        let denial = #"(?i)(?:unsupported_country|openai(?:'s|’s)?\s+services\s+are\s+not\s+available\s+in\s+your\s+country|chatgpt\s+is\s+(?:currently\s+)?not\s+available\s+in\s+your\s+(?:country|region))"#
        if page.html.range(of: denial, options: .regularExpression) != nil { return .regionRestricted(loc) }
        if let loc, Self.blockedRegions.contains(loc) { return .regionRestricted(loc) }
        let challenges = ["just a moment", "verify you are human", "cf-mitigated", "attention required", "enable javascript and cookies"]
        if page.status == 403 || page.status == 451 {
            return challenges.contains(where: lower.contains) ? .indeterminate : .regionRestricted(loc)
        }
        guard page.url.scheme == "https",
              let host = page.url.host?.lowercased(), host == "chatgpt.com" || host.hasSuffix(".chatgpt.com"),
              page.status == 200, mediaType == "text/html" else { return .indeterminate }
        guard !challenges.contains(where: lower.contains), lower.contains("chatgpt"), let loc else { return .indeterminate }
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
        if lower.contains("www.google.cn") {
            return .regionRestricted("CN")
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
    private static let youtubeConsentCookie =
        "CONSENT=YES+cb.20220301-11-p0.en+FX+700; SOCS=CAISNQgDEitib3FfaWRlbnRpdHlmcm9udGVuZHVpc2VydmVyXzIwMjMwODI5LjA3X3AxGgJlbiADGgYIgJnPpwY"
    private static let byteLimit = 8 * 1024 * 1024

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
        do {
            let trace = try? await fetch(proxy, chatGPTTraceURL)
            try Task.checkCancellation()
            let page = try await fetch(proxy, chatGPTURL)
            return ChatGPTRegionEvaluation(trace: trace, page: page).regionResult
        }
        catch URLError.timedOut { return .timeout }
        catch URLError.cannotConnectToHost { return .proxyUnavailable }
        catch URLError.userAuthenticationRequired { return .proxyAuthRequired }
        catch URLError.cannotParseResponse, URLError.httpTooManyRedirects, URLError.dataLengthExceedsMaximum { return .indeterminate }
        catch { return .unreachable }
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
        self.curlArguments(proxy: proxy, target: target, accept: "text/html,text/plain", maxTime: 15, maxBytes: self.byteLimit)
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
        arguments += ["--write-out", "\n%{response_code}\n%{content_type}\n%{url_effective}\n%{http_connect}", target]
        return arguments
    }

    static func fetchPage(proxy: URL, target: String) async throws -> GeminiPage {
        try await self.runCurl(arguments: self.curlArguments(proxy: proxy, target: target), maxBytes: self.byteLimit)
    }

    static func fetchJSON(proxy: URL, target: String, maxTime: Int = 10) async throws -> GeminiPage {
        let limit = 256 * 1024
        let args = self.curlArguments(
            proxy: proxy,
            target: target,
            accept: "application/json,text/plain",
            maxTime: maxTime,
            maxBytes: limit)
        return try await self.runCurl(arguments: args, maxBytes: limit)
    }

    private static func runCurl(arguments: [String], maxBytes: Int) async throws -> GeminiPage {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = arguments
        process.environment = ["LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try process.run()
        return try await withTaskCancellationHandler {
            // Pipe reads and Process.waitUntilExit() are blocking calls. Keep them off
            // Swift's cooperative pool so cancellation and the timeout can still run.
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result { try Self.readResponse(process: process, output: output, maxBytes: maxBytes) })
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    private static func readResponse(process: Process, output: Pipe, maxBytes: Int) throws -> GeminiPage {
        defer { try? output.fileHandleForReading.close() }
        var bytes = Data()
        while let chunk = try output.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
            guard bytes.count + chunk.count <= maxBytes + 8192 else {
                if process.isRunning { process.terminate() }
                throw URLError(.dataLengthExceedsMaximum)
            }
            bytes.append(chunk)
        }
        process.waitUntilExit()
        return try parseResponse(bytes, exitStatus: process.terminationStatus, maxBytes: maxBytes)
    }

    static func parseResponse(_ output: Data, exitStatus: Int32, maxBytes: Int = byteLimit) throws -> GeminiPage {
        var bytes = output
        let fields = (0..<4).compactMap { _ -> String? in
            guard let separator = bytes.lastIndex(of: 10) else { return nil }
            let field = String(decoding: bytes.suffix(from: separator + 1), as: UTF8.self)
            bytes = bytes.prefix(upTo: separator)
            return field
        }
        if fields.first == "407" { throw URLError(.userAuthenticationRequired) }
        switch exitStatus {
        case 0: break
        case 5, 7: throw URLError(.cannotConnectToHost)
        case 28: throw URLError(.timedOut)
        case 47: throw URLError(.httpTooManyRedirects)
        case 63: throw URLError(.dataLengthExceedsMaximum)
        default: throw URLError(.networkConnectionLost)
        }
        guard bytes.count <= maxBytes else { throw URLError(.dataLengthExceedsMaximum) }
        guard fields.count == 4, let finalURL = URL(string: fields[1]), finalURL.host != nil,
              let status = Int(fields[3]), (100...599).contains(status) else {
            throw URLError(.cannotParseResponse)
        }
        return GeminiPage(url: finalURL, status: status, contentType: fields[2], html: String(decoding: bytes, as: UTF8.self))
    }
}
