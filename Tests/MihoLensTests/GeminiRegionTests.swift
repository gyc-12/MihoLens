import Darwin
import Foundation
import Testing

@testable import MihoLens

struct GeminiRegionTests {
    private let legacyPositive = #"<script>var data=[45631641,null,true,2,1,200,"USA"];</script>"#
    private let jsonPositive = #"<script>window.WIZ_global_data={"45631641":true,"x":[4,2,1,200,"USA"]};</script>"#

    private func page(_ html: String, status: Int = 200, url: String = GeminiRegionProbe.url, type: String = "text/html; charset=utf-8") -> GeminiPage {
        GeminiPage(url: URL(string: url)!, status: status, contentType: type, html: html)
    }

    @Test func readableRegionalRefusalsOverrideHttpSuccessAndPositiveMarkers() {
        for message in ["Gemini 目前不支持你所在的地区。敬请期待！", "Gemini目前不支持您所在的地区。",
                        "Gemini isn&#39;t currently supported in your country. Stay tuned!", "Gemini is not available in your region."] {
            #expect(page("<p>\(message)</p>").regionResult == .regionRestricted(nil))
            #expect(page(legacyPositive + "<h1>\(message)</h1>").regionResult == .regionRestricted("USA"))
            #expect(page(jsonPositive + "<h1>\(message)</h1>").regionResult == .regionRestricted("USA"))
        }
        #expect(page(#"<script>[4,2,1,200,\"HKG\"]</script>"#).regionResult == .regionRestricted("HKG"))
        #expect(page("Gemini isn't supported in your country", status: 403).regionResult == .regionRestricted(nil))
        #expect(page("<p>Gemini isn't supported in your country</p>", url: "https://gemini.google.com/unavailable").regionResult == .regionRestricted(nil))
    }

    @Test func onlyRecognizedGeminiHtmlWithPositiveSignalsCanPass() {
        #expect(page(legacyPositive).regionResult == .regionSupported("USA"))
        #expect(page(jsonPositive).regionResult == .regionSupported("USA"))
        #expect(page(jsonPositive, url: "https://gemini.google.com/u/0/app").regionResult == .regionSupported("USA"))
        for html in ["Sign in to Google", "Welcome to Gemini", #"[null,2,1,200,"USA"]"#, "45631641,null,true",
                     legacyPositive.replacingOccurrences(of: "true", with: "false"), legacyPositive + "[45631641,null,false]",
                     jsonPositive.replacingOccurrences(of: "true", with: "false"), jsonPositive + #"{"45631641":false}"#,
                     legacyPositive + #"[9,2,1,200,"CAN"]"#, legacyPositive + "Verify you are human", legacyPositive + "Sign in - Google Accounts",
                     legacyPositive.replacingOccurrences(of: "USA", with: "ZZZ"), legacyPositive + "<script>var msg='Gemini 目前不支持你所在的地区。'</script>"] {
            guard case .unconfirmed = page(html).regionResult else { Issue.record("Expected an unconfirmed result: \(html)"); continue }
        }
        for (url, issue) in [("https://accounts.google.com/", RegionCheckIssue.login), ("https://consent.google.com/", .verification),
                             ("https://gemini.google.com/sorry/", .verification), ("http://gemini.google.com/", .unexpectedPage),
                             ("https://www.google.com/sorry/index", .verification), ("https://gemini.google.com/help", .unexpectedPage)] {
            #expect(page(legacyPositive, url: url).regionResult == .unconfirmed(issue))
        }
        for status in [302, 401, 403, 451, 500] { #expect(page(legacyPositive, status: status).regionResult == .unconfirmed(.httpStatus(status))) }
        #expect(page(legacyPositive, status: 429).regionResult == .unconfirmed(.verification))
        #expect(page(legacyPositive, type: "application/json").regionResult == .unconfirmed(.nonHTML))
        #expect(page("", status: 503, type: "text/plain").regionResult == .unconfirmed(.httpStatus(503)))
        #expect(page("").regionResult == .unconfirmed(.invalidResponse))
        #expect(page("Unusual traffic", status: 403).regionResult == .unconfirmed(.verification))
        #expect(page(legacyPositive.replacingOccurrences(of: "true", with: "false")).regionResult == .unconfirmed(.flagOff("USA")))
        #expect(page("<script>const translation='Gemini 目前不支持你所在的地区。'</script>").regionResult == .unconfirmed(.conflicting))
    }

    @Test func geminiRedirectsUseOnlyAnEmptyInMemoryCookieStore() throws {
        let proxy = try #require(URL(string: "http://127.0.0.1:58123"))
        for target in [GeminiRegionProbe.url, "https://gemini.google.com/"] {
            let arguments = GeminiRegionProbe.curlArguments(proxy: proxy, target: target)
            let cookie = try #require(arguments.firstIndex(of: "--cookie"))
            #expect(arguments[cookie + 1].isEmpty)
            #expect(arguments.first == "--disable")
            #expect(!arguments.contains("--cookie-jar"))
            #expect(!arguments.contains { $0.hasPrefix("Cookie:") })
            #expect(arguments.contains("--location"))
            let limit = try #require(arguments.firstIndex(of: "--max-redirs"))
            #expect(arguments[limit + 1] == "8")
        }
        for target in [GeminiRegionProbe.googleLocationURL, GeminiRegionProbe.chatGPTURL, "https://gemini.google.com.example/"] {
            let arguments = GeminiRegionProbe.curlArguments(proxy: proxy, target: target)
            #expect(!arguments.contains("--cookie"))
            #expect(arguments.contains { $0.hasPrefix("Cookie: CONSENT=") } == (target == GeminiRegionProbe.googleLocationURL))
        }
    }

    @Test func curlFailuresHaveDistinctReasonsForBothSites() async throws {
        let proxy = try #require(URL(string: "http://127.0.0.1:58123"))
        for (exitStatus, issue) in [(Int32(47), RegionCheckIssue.redirectLimit), (63, .responseTooLarge), (0, .invalidResponse)] {
            let outcome = await BatchAIUnlockTarget.geminiAndGoogle.checkOutcome(proxy: proxy) { _, _ in
                try GeminiRegionProbe.parseResponse(Data(), exitStatus: exitStatus)
            }
            #expect(outcome.result == .unconfirmed(issue))
            #expect(outcome.googleLocation == .unconfirmed(issue))
        }
        let metadata = "\n200\ntext/html; charset=utf-8\nhttps://gemini.google.com/app\n200"
        let finalPage = try GeminiRegionProbe.parseResponse(Data((legacyPositive + metadata).utf8), exitStatus: 0)
        #expect(finalPage.regionResult == .regionSupported("USA"))
        for language in AppLanguage.allCases {
            let reasons: [RegionCheckIssue] = [.redirectLimit, .verification, .invalidResponse, .nonHTML, .unexpectedPage, .responseTooLarge]
            let labels = reasons.map { $0.title(language: language) }
            #expect(Set(labels).count == reasons.count)
            #expect(!labels.contains { $0.hasPrefix("ui.") })
            #expect(RegionCheckIssue.httpStatus(503).title(language: language) == "HTTP 503")
            #expect(RegionCheckIssue.missingFlag("USA").title(language: language).contains("USA"))
        }
    }

    @Test func alternateFlagsAndSameProxyFallbackRequireConsistentEvidence() async throws {
        let proxy = try #require(URL(string: "http://127.0.0.1:58001"))
        for fixture in [legacyPositive, jsonPositive] {
            let alternate = fixture.replacingOccurrences(of: "45631641", with: "45617354")
            #expect(page(alternate).regionResult == .regionSupported("USA"))
            #expect(page(alternate + "45631641,null,false").regionResult == .unconfirmed(.conflicting))
            for code in ["USA", "CAN"] {
                let result = await GeminiRegionProbe.check(proxy: proxy) { usedProxy, target in
                    #expect(usedProxy == proxy)
                    if target == GeminiRegionProbe.url { return page("[0,2,1,200,\"\(code)\"]") }
                    #expect(target == "https://gemini.google.com/")
                    return page(alternate, url: target)
                }
                #expect(result == (code == "USA" ? .regionSupported("USA") : .unconfirmed(.conflicting)))
            }
        }
        for (body, issue) in [("Verify you are human", RegionCheckIssue.verification), (legacyPositive + "45617354,null,false", .conflicting)] {
            let result = await GeminiRegionProbe.check(proxy: proxy) { _, target in
                #expect(target == GeminiRegionProbe.url)
                return page(body)
            }
            #expect(result == .unconfirmed(issue))
        }
    }

    @Test func chatGPTRegionCheckDistinguishesSupportedBlockedAndChallenges() {
        let usTrace = page("fl=1\nh=chatgpt.com\nloc=US\n", url: GeminiRegionProbe.chatGPTTraceURL, type: "text/plain")
        let hkTrace = page("fl=1\nh=chatgpt.com\nloc=HK\n", url: GeminiRegionProbe.chatGPTTraceURL, type: "text/plain")
        let okPage = page("<html class=\"chatgpt-theme\"><title>ChatGPT</title></html>", url: GeminiRegionProbe.chatGPTURL)
        let challengePage = page("<html><title>Just a moment...</title></html>", status: 403, url: GeminiRegionProbe.chatGPTURL)
        let blockedPage = page("<html>OpenAI's services are not available in your country.</html>", status: 403, url: GeminiRegionProbe.chatGPTURL)

        #expect(ChatGPTRegionEvaluation(trace: usTrace, page: okPage).regionResult == .regionSupported("US"))
        #expect(ChatGPTRegionEvaluation(trace: hkTrace, page: okPage).regionResult == .regionRestricted("HK"))
        #expect(ChatGPTRegionEvaluation(trace: usTrace, page: blockedPage).regionResult == .regionRestricted("US"))
        #expect(ChatGPTRegionEvaluation(trace: usTrace, page: challengePage).regionResult == .indeterminate)
        #expect(ChatGPTRegionEvaluation(trace: nil, page: okPage).regionResult == .indeterminate)
    }

    private struct Controller: MihomoAPITransporting {
        let config: String
        func request<Value: Decodable>(_ endpoint: Endpoint) async throws -> Value {
            guard case .getConfigs = endpoint else { Issue.record("Region check must not use the delay API"); throw APIError.invalidURL }
            return try JSONDecoder().decode(Value.self, from: Data(config.utf8))
        }
        func requestNoResponse(_ endpoint: Endpoint) async throws { Issue.record("A check must not change the route") }
    }

    @Test func checksCurrentCorePortAndNeverFallsBackToADelayOrLocalDirect() async {
        for (config, host, endpoint) in [(#"{"mixed-port":8000,"port":8001}"#, "remote.example", "http://remote.example:8000"),
                                        (#"{"port":8001}"#, "::1", "http://[::1]:8001"),
                                        (#"{"port":8001}"#, "0.0.0.0", "http://127.0.0.1:8001"),
                                        (#"{"port":8001}"#, "::", "http://[::1]:8001"),
                                        (#"{"mixed-port":0,"socks-port":8002}"#, "127.0.0.1", "socks5h://127.0.0.1:8002")] {
            let result = await GeminiRegionProbe.check(client: Controller(config: config), host: host) { proxy, target in
                #expect(proxy.absoluteString == endpoint)
                #expect(target == "https://gemini.google.com/app")
                return page("Gemini 目前不支持你所在的地区。敬请期待！")
            }
            #expect(result == .regionRestricted(nil))
        }
        #expect(await ReachabilitySite.gemini.check(group: "us", client: Controller(config: #"{"port":0,"socks-port":99999}"#), proxyHost: "remote.example") == .proxyUnavailable)
        #expect(await ReachabilitySite.chatGPTRegion.check(group: "us", client: Controller(config: #"{"port":0}"#), proxyHost: "remote.example") == .proxyUnavailable)
        #expect(await ReachabilitySite.gemini.check(group: "us", client: Controller(config: "invalid"), proxyHost: nil) == .controllerError)
        let result = await GeminiRegionProbe.check(client: Controller(config: #"{"port":8001}"#), host: "localhost") { _, _ in throw URLError(.timedOut) }
        #expect(result == .timeout)
    }

    @Test func loginRedirectCannotBeUpgradedToSuccessByTheMarketingHomepage() async {
        for (body, expected) in [(jsonPositive, SiteCheckResult.unconfirmed(.login)), ("Gemini 目前不支持你所在的地区。敬请期待！", .regionRestricted(nil))] {
            let result = await GeminiRegionProbe.check(client: Controller(config: #"{"port":8000}"#), host: "localhost") { _, target in
                if target == GeminiRegionProbe.url { return page("Sign in", url: "https://accounts.google.com/signin") }
                #expect(target == "https://gemini.google.com/")
                return page(body, url: target)
            }
            #expect(result == expected)
        }
    }

    @Test func realFetcherUsesOnlyExplicitProxyAndReportsAuthentication() async throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        try #require(listener >= 0)
        defer { close(listener) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        try #require(withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, length) } } == 0)
        try #require(listen(listener, 1) == 0)
        try #require(withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &length) } } == 0)
        let port = UInt16(bigEndian: address.sin_port)
        let server = Task.detached { () -> String in
            var descriptor = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, 5000) > 0 else { return "" }
            let socket = accept(listener, nil, nil)
            guard socket >= 0 else { return "" }
            defer { close(socket) }
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = recv(socket, &buffer, buffer.count, 0)
            let response = Array("HTTP/1.1 407 Proxy Authentication Required\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
            _ = send(socket, response, response.count, 0)
            return String(decoding: buffer.prefix(max(0, count)), as: UTF8.self)
        }
        let result = await ReachabilitySite.gemini.check(group: "unused", client: Controller(config: "{\"port\":\(port)}"), proxyHost: "127.0.0.1")
        let request = await server.value
        #expect(request.hasPrefix("CONNECT gemini.google.com:443 HTTP/"))
        #expect(!request.lowercased().contains("authorization:"))
        #expect(result == .proxyAuthRequired)
    }
}
