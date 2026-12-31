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
        #expect(ChatGPTRegionEvaluation(trace: usTrace, page: challengePage).regionResult == .unconfirmed(.challenge))
        #expect(ChatGPTRegionEvaluation(trace: nil, page: okPage).regionResult == .indeterminate)
    }

    @Test func processCaptureHandlesHighConcurrencyFastExitAndLargeOutput() async throws {
        let count = 32
        let clock = ContinuousClock()
        let started = clock.now
        let outputs = try await withThrowingTaskGroup(of: (Int, GeminiProcessOutput).self) { group in
            for index in 0..<count {
                group.addTask {
                    let script = "printf 'payload-\(index)-'; i=0; while [ \"$i\" -lt 64 ]; do printf '0123456789abcdef'; i=$((i+1)); done"
                    let output = try await GeminiRegionProbe.captureProcess(
                        executableURL: URL(fileURLWithPath: "/bin/sh"),
                        arguments: ["-c", script],
                        maxBytes: 4096,
                        hardTimeout: .seconds(5))
                    return (index, output)
                }
            }
            var results: [(Int, GeminiProcessOutput)] = []
            for try await item in group { results.append(item) }
            return results
        }
        #expect(clock.now - started < .seconds(5))
        #expect(outputs.count == count)
        for (index, output) in outputs {
            #expect(output.exitStatus == 0)
            let expected = "payload-\(index)-" + String(repeating: "0123456789abcdef", count: 64)
            #expect(String(decoding: output.data, as: UTF8.self) == expected)
        }

        // Larger output must be fully drained even when the child exits before the reader finishes.
        let large = try await GeminiRegionProbe.captureProcess(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "/usr/bin/yes '0123456789abcdef' | /usr/bin/head -c 100000"],
            maxBytes: 128 * 1024,
            hardTimeout: .seconds(5))
        #expect(large.exitStatus == 0)
        #expect(large.data.count == 100_000)
        #expect(String(decoding: large.data.prefix(16), as: UTF8.self) == "0123456789abcdef")
    }

    @Test func processCaptureHardTimeoutTerminatesHangingChildAndResumesBounded() async throws {
        let directory = try self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let pidFile = directory.appendingPathComponent("timeout.pid")
        let clock = ContinuousClock()
        let started = clock.now

        do {
            _ = try await GeminiRegionProbe.captureProcess(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "echo $$ > \"$1\"; exec /bin/sleep 30", "sh", pidFile.path],
                maxBytes: 4096,
                hardTimeout: .milliseconds(250))
            Issue.record("Expected hard timeout for a hanging subprocess")
        } catch let error as URLError {
            #expect(error.code == .timedOut)
        } catch {
            Issue.record("Expected URLError.timedOut, got \(error)")
        }

        let elapsed = clock.now - started
        #expect(elapsed >= .milliseconds(200))
        #expect(elapsed < .seconds(3))
        let pid = try #require(await self.waitForPID(in: pidFile))
        let exited = await self.waitForProcessExit(pid)
        if !exited { _ = Darwin.kill(pid, SIGKILL) }
        #expect(exited)
    }

    @Test func processCaptureCancellationTerminatesChildAndResumesImmediately() async throws {
        let directory = try self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let pidFile = directory.appendingPathComponent("cancel.pid")
        let task = Task {
            try await GeminiRegionProbe.captureProcess(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "echo $$ > \"$1\"; exec /bin/sleep 30", "sh", pidFile.path],
                maxBytes: 4096,
                hardTimeout: .seconds(10))
        }
        let pid = try #require(await self.waitForPID(in: pidFile))
        let clock = ContinuousClock()
        let started = clock.now
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Expected cancellation")
        } catch is CancellationError {
            // Expected.
        } catch {
            Issue.record("Expected CancellationError, got \(error)")
        }
        #expect(clock.now - started < .seconds(2))
        let exited = await self.waitForProcessExit(pid)
        if !exited { _ = Darwin.kill(pid, SIGKILL) }
        #expect(exited)
    }

    @Test func processCaptureStopsOversizedOutputAndTerminatesProducer() async throws {
        let directory = try self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let pidFile = directory.appendingPathComponent("overflow.pid")
        let clock = ContinuousClock()
        let started = clock.now

        do {
            _ = try await GeminiRegionProbe.captureProcess(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "echo $$ > \"$1\"; exec /usr/bin/yes '0123456789abcdef'", "sh", pidFile.path],
                maxBytes: 1024,
                hardTimeout: .seconds(5))
            Issue.record("Expected response-too-large failure")
        } catch let error as URLError {
            #expect(error.code == .dataLengthExceedsMaximum)
        } catch {
            Issue.record("Expected URLError.dataLengthExceedsMaximum, got \(error)")
        }

        #expect(clock.now - started < .seconds(3))
        let pid = try #require(await self.waitForPID(in: pidFile))
        let exited = await self.waitForProcessExit(pid)
        if !exited { _ = Darwin.kill(pid, SIGKILL) }
        #expect(exited)
    }

    @Test func processCaptureLostTerminationNotificationStillBoundsAndCleansUp() async throws {
        // EOF arrived, but the termination notification never reaches the coordinator.
        let clock = ContinuousClock()
        let started = clock.now
        do {
            _ = try await GeminiRegionProbe.captureProcess(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "printf 'done'"],
                maxBytes: 1024,
                hardTimeout: .milliseconds(200),
                terminationNotificationEnabled: false)
            Issue.record("Expected timeout when termination notification is lost")
        } catch let error as URLError {
            #expect(error.code == .timedOut)
        } catch {
            Issue.record("Expected URLError.timedOut, got \(error)")
        }
        #expect(clock.now - started >= .milliseconds(150))
        #expect(clock.now - started < .seconds(3))

        // A still-running child with lost exit notification is also bounded and terminated.
        let directory = try self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let pidFile = directory.appendingPathComponent("lost.pid")
        do {
            _ = try await GeminiRegionProbe.captureProcess(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "echo $$ > \"$1\"; exec /bin/sleep 30", "sh", pidFile.path],
                maxBytes: 1024,
                hardTimeout: .milliseconds(250),
                terminationNotificationEnabled: false)
            Issue.record("Expected timeout with a hanging child and lost notification")
        } catch let error as URLError {
            #expect(error.code == .timedOut)
        } catch {
            Issue.record("Expected URLError.timedOut, got \(error)")
        }
        let pid = try #require(await self.waitForPID(in: pidFile))
        let exited = await self.waitForProcessExit(pid)
        if !exited { _ = Darwin.kill(pid, SIGKILL) }
        #expect(exited)
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("miholens-curl-process-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    private func waitForPID(in file: URL, timeout: Duration = .seconds(3)) async -> pid_t? {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let raw = try? String(contentsOf: file, encoding: .utf8),
               let pid = pid_t(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            {
                return pid
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }

    private func waitForProcessExit(_ pid: pid_t, timeout: Duration = .seconds(3)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if Darwin.kill(pid, 0) != 0, errno == ESRCH { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return Darwin.kill(pid, 0) != 0 && errno == ESRCH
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
        #expect(await GeminiRegionProbe.check(client: Controller(config: #"{"port":0,"socks-port":99999}"#), host: "remote.example") { _, _ in
            Issue.record("No proxy port should not fetch")
            throw URLError(.badURL)
        } == .proxyUnavailable)
        #expect(await GeminiRegionProbe.checkChatGPT(client: Controller(config: #"{"port":0}"#), host: "remote.example") { _, _ in
            Issue.record("No proxy port should not fetch")
            throw URLError(.badURL)
        } == .proxyUnavailable)
        #expect(await GeminiRegionProbe.check(client: Controller(config: "invalid"), host: nil) { _, _ in
            Issue.record("Invalid config should not fetch")
            throw URLError(.badURL)
        } == .controllerError)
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
        let result = await GeminiRegionProbe.check(proxy: URL(string: "http://127.0.0.1:\(port)")!)
        let request = await server.value
        #expect(request.hasPrefix("CONNECT gemini.google.com:443 HTTP/"))
        #expect(!request.lowercased().contains("authorization:"))
        #expect(result == .proxyAuthRequired)
    }
}
