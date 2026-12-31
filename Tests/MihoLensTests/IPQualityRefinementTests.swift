import Foundation
import Testing

@testable import MihoLens

private actor AsyncGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if self.opened { return }
        await withCheckedContinuation { continuation in
            self.waiters.append(continuation)
        }
    }

    func open() {
        guard !self.opened else { return }
        self.opened = true
        let pending = self.waiters
        self.waiters.removeAll()
        for continuation in pending {
            continuation.resume()
        }
    }
}

struct IPQualityRefinementTests {
    @Test func batchParsingKeepsTypesFlagsAndEffectiveRisk() throws {
        // IPQuery: is_datacenter == false stays unknown; complete boolean keys -> .complete coverage.
        let ipQueryUnknownData = Data(
            #"{"ip":"192.0.2.10","isp":{"asn":"AS64510","org":"Example Net"},"location":{"country_code":"US"},"risk":{"is_mobile":false,"is_vpn":false,"is_tor":false,"is_proxy":false,"is_datacenter":false,"risk_score":25}}"#.utf8)
        let batchUnknown = try #require(BatchIPQualityProbe.parseIPQuery(ipQueryUnknownData))
        #expect(batchUnknown.ipType == .unknown)
        #expect(batchUnknown.effectiveRiskLevel == .clean && batchUnknown.isLowRisk)
        #expect(batchUnknown.riskFlagCoverage == .complete)
        #expect(batchUnknown.actualScoreSource == .ipQuery)
        #expect(batchUnknown.actualScoreFamily == .ipv4)

        // Missing or partial risk booleans never claim complete coverage.
        let scoreOnly = try #require(BatchIPQualityProbe.parseIPQuery(Data(#"{"ip":"192.0.2.10","risk":{"risk_score":5}}"#.utf8)))
        #expect(scoreOnly.riskFlagCoverage == .unchecked && !scoreOnly.checkedRiskFlags)
        let partialFlags = try #require(BatchIPQualityProbe.parseIPQuery(Data(#"{"ip":"192.0.2.10","risk":{"is_vpn":false,"risk_score":5}}"#.utf8)))
        #expect(partialFlags.riskFlagCoverage == .partial && partialFlags.checkedRiskFlags)

        // H6: Low-score Tor / VPN / Proxy must escalate consistently across batch filters and low-risk copy.
        let lowScoreTorData = Data(#"{"ip":"192.0.2.10","risk":{"is_tor":true,"is_vpn":false,"is_proxy":false,"risk_score":5}}"#.utf8)
        let batchTor = try #require(BatchIPQualityProbe.parseIPQuery(lowScoreTorData))
        #expect(batchTor.effectiveRiskLevel == .high)
        #expect(!batchTor.isLowRisk && batchTor.isElevatedOrHighRisk)
        let torItem = BatchIPQualityNodeItem(nodeName: "TorNode", orderIndex: 0, status: .completed(report: batchTor, elapsedMs: 100))
        #expect(!BatchIPQualityFilter.lowRisk.matches(torItem.status))
        #expect(BatchIPQualityFilter.elevatedRisk.matches(torItem.status))
        #expect(BatchIPQualityCandidateBuilder.lowRiskNodeNames(from: [torItem]).isEmpty)

        let lowScoreVPNData = Data(#"{"ip":"192.0.2.10","risk":{"is_tor":false,"is_vpn":true,"is_proxy":false,"risk_score":8}}"#.utf8)
        let batchVPN = try #require(BatchIPQualityProbe.parseIPQuery(lowScoreVPNData))
        #expect(batchVPN.effectiveRiskLevel == .moderate && !batchVPN.isLowRisk)

        // Mobile & IPPure 35 score consistency.
        let ipQueryMobileData = Data(
            #"{"ip":"192.0.2.10","isp":{"asn":"AS64511","org":"Carrier Mobile"},"location":{"country_code":"US"},"risk":{"is_mobile":true,"is_vpn":false,"is_tor":false,"is_proxy":false,"is_datacenter":false,"risk_score":12}}"#.utf8)
        let batchMobile = try #require(BatchIPQualityProbe.parseIPQuery(ipQueryMobileData))
        #expect(batchMobile.ipType == .mobile)

        let ipPure35Data = Data(
            #"{"ip":"192.0.2.10","asn":64512,"asOrganization":"Home Net","countryCode":"US","fraudScore":35,"isResidential":true,"isBroadcast":false}"#.utf8)
        let batchPure35 = try #require(BatchIPQualityProbe.parseIPPure(ipPure35Data))
        #expect(batchPure35.effectiveRiskLevel == .clean && batchPure35.purityTier == .low)
        #expect(batchPure35.riskFlagCoverage == .unchecked)

        // ipwho.is "isp" maps to .isp (distinct from explicit "residential").
        #expect(BatchIPQualityProbe.parseIPWhoIsType(
            Data(#"{"ip":"192.0.2.10","success":true,"connection":{"type":"isp"}}"#.utf8),
            expectedIP: "192.0.2.10") == .isp)
        #expect(BatchIPQualityProbe.parseIPWhoIsType(
            Data(#"{"ip":"192.0.2.10","success":true,"connection":{"type":"residential"}}"#.utf8),
            expectedIP: "192.0.2.10") == .residential)
        #expect(BatchIPQualityProbe.parseIPWhoIsType(
            Data(#"{"ip":"192.0.2.10","success":true,"connection":{"type":"mobile"}}"#.utf8),
            expectedIP: "192.0.2.10") == .mobile)
    }

    @Test func curlMetadataParsesHeadersLegacyBodySentinel407AndHTTPDate() throws {
        let body = "<html>Just a moment</html>"
        let sentinelOutput = Data((
            body + GeminiRegionProbe.metaSentinel +
                "403\ntext/html; charset=utf-8\nhttps://chatgpt.com/\n200\nchallenge\n42"
        ).utf8)
        let parsed = try GeminiRegionProbe.parseResponse(sentinelOutput, exitStatus: 0)
        #expect(parsed.status == 403 && parsed.isCloudflareChallengeHeader && parsed.retryAfterSeconds == 42 && parsed.html == body)

        // HTTP-date Retry-After parses into non-negative seconds.
        let futureDate = Date(timeIntervalSinceNow: 120)
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let httpDatePage = GeminiPage(
            url: URL(string: "https://my.ippure.com/v1/info")!,
            status: 429,
            contentType: "text/plain",
            html: "",
            retryAfter: fmt.string(from: futureDate))
        let delta = try #require(httpDatePage.retryAfterSeconds)
        #expect(delta >= 100 && delta <= 130)

        // Unexpanded %header{...} literal from older curl is ignored gracefully.
        let unexpanded = Data((
            "ok" + GeminiRegionProbe.metaSentinel +
                "200\ntext/plain\nhttps://claude.ai/cdn-cgi/trace\n200\n%header{cf-mitigated}\n%header{retry-after}"
        ).utf8)
        let fallbackParsed = try GeminiRegionProbe.parseResponse(unexpanded, exitStatus: 0)
        #expect(fallbackParsed.cfMitigated == nil && fallbackParsed.retryAfter == nil)

        // Legacy 4-field output whose body happens to contain the sentinel still parses cleanly.
        let legacyWithSentinelBody = Data((
            "prefix" + GeminiRegionProbe.metaSentinel + "body-tail\n200\ntext/html\nhttps://gemini.google.com/app\n200"
        ).utf8)
        let legacyParsed = try GeminiRegionProbe.parseResponse(legacyWithSentinelBody, exitStatus: 0)
        #expect(legacyParsed.status == 200 && legacyParsed.url.host == "gemini.google.com")

        // Final HTTP 407 throws proxy auth error even when http_connect is 000.
        let authOutput = Data(("" + GeminiRegionProbe.metaSentinel + "407\ntext/plain\nhttps://chatgpt.com/\n000\n\n").utf8)
        #expect(throws: URLError(.userAuthenticationRequired)) {
            _ = try GeminiRegionProbe.parseResponse(authOutput, exitStatus: 0)
        }
    }

    @Test func targetSiteStatusAndTraceIPPreserveObservationOnErrorsAndAvoidFalsePositives() async throws {
        let trace = GeminiPage(
            url: URL(string: GeminiRegionProbe.chatGPTTraceURL)!,
            status: 200,
            contentType: "text/plain",
            html: "fl=1\nh=chatgpt.com\nip=203.0.113.45\nloc=US\n")
        // 429 and challenge header take priority over denial text buried in scripts.
        let rateLimitWithScript = GeminiPage(
            url: URL(string: GeminiRegionProbe.chatGPTURL)!,
            status: 429,
            contentType: "text/html",
            html: #"<script>var m="unsupported_country";</script>Too Many Requests"#,
            retryAfter: "15")
        let cfHeaderWithScript = GeminiPage(
            url: URL(string: GeminiRegionProbe.chatGPTURL)!,
            status: 403,
            contentType: "text/html",
            html: #"<script>var m="OpenAI's services are not available in your country";</script><body>Forbidden</body>"#,
            cfMitigated: "challenge")
        let plain403 = GeminiPage(
            url: URL(string: GeminiRegionProbe.chatGPTURL)!,
            status: 403,
            contentType: "text/html",
            html: "<html><body>Access denied by policy</body></html>")

        #expect(ChatGPTRegionEvaluation(trace: trace, page: rateLimitWithScript).regionResult == .unconfirmed(.rateLimited))
        #expect(ChatGPTRegionEvaluation(trace: trace, page: cfHeaderWithScript).regionResult == .unconfirmed(.challenge))
        #expect(ChatGPTRegionEvaluation(trace: trace, page: plain403).regionResult == .unconfirmed(.accessDenied))

        // Claude: generic 503 "App unavailable" without region language must NOT report regionRestricted.
        let claudeTrace = GeminiPage(
            url: URL(string: NetworkDiagnosticsProbe.claudeTraceURL)!,
            status: 200,
            contentType: "text/plain",
            html: "ip=2001:0DB8::0001\nloc=US\n")
        let claudeOutage = GeminiPage(
            url: URL(string: NetworkDiagnosticsProbe.claudeURL)!,
            status: 503,
            contentType: "text/html",
            html: "<html><body>App unavailable, please try again later.</body></html>")
        #expect(ClaudeRegionEvaluation(trace: claudeTrace, page: claudeOutage).regionResult == .indeterminate)

        // Trace IP is preserved even when the main page request times out.
        let proxy = try #require(URL(string: "http://127.0.0.1:59301"))
        let chatTimeout = await GeminiRegionProbe.checkChatGPTWithObservation(proxy: proxy) { _, target in
            if target == GeminiRegionProbe.chatGPTTraceURL { return trace }
            throw URLError(.timedOut)
        }
        #expect(chatTimeout.result == .timeout && chatTimeout.observedIP == "203.0.113.45")

        let claudeTimeout = await NetworkDiagnosticsProbe.checkClaudeWithObservation(proxy: proxy) { _, target in
            if target == NetworkDiagnosticsProbe.claudeTraceURL { return claudeTrace }
            throw URLError(.timedOut)
        }
        #expect(claudeTimeout.result == .timeout && claudeTimeout.observedIP == "2001:db8::1")

        // Google Geo ignores weak incidental text and lookalike hosts like google.cn.example.org.
        let lookalike = GeminiPage(
            url: URL(string: GeminiRegionProbe.googleLocationURL)!,
            status: 200,
            contentType: "text/html; charset=utf-8",
            html: #"<html><head><link rel="canonical" href="https://www.google.cn.example.org/"></head></html>"#)
        #expect(GoogleLocationEvaluation(page: lookalike).regionResult == .unconfirmed(.missingRegion))
    }

    @Test func CIDRPrefixHelpersHandleEdgePrefixesAndInvalidInputs() {
        #expect(IPCIDRMatcher.matches("1.2.3.4", cidr: "0.0.0.0/0"))
        #expect(IPCIDRMatcher.matches("198.18.0.5", cidr: "198.18.0.5/32"))
        #expect(!IPCIDRMatcher.matches("198.18.0.6", cidr: "198.18.0.5/32"))
        #expect(IPCIDRMatcher.matches("2001:db8::1", cidr: "2001:db8::1/128"))
        #expect(IPCIDRMatcher.matches("2001:db8::1", cidr: "2001:db8::0/127"))
        #expect(!IPCIDRMatcher.matches("2001:db8::2", cidr: "2001:db8::0/127"))
        #expect(!IPCIDRMatcher.matches("198.18.0.5", cidr: "198.18.0.0/33"))
        #expect(!IPCIDRMatcher.matches("2001:db8::1", cidr: "2001:db8::/129"))
        #expect(!IPCIDRMatcher.matches("198.18.0.5", cidr: "fc00::/18"))
        #expect(!IPCIDRMatcher.matches("198.18.0.5\0", cidr: "198.18.0.0/16"))
        #expect(IPCIDRMatcher.ipv4Prefix24("192.0.2.155") == "192.0.2.0/24")
        #expect(IPCIDRMatcher.ipv6Prefix("2001:0db8:85a3:0001:1234:5678:9abc:def0", bits: 64) == "2001:db8:85a3:1::/64")
    }

    @Test func targetResolutionSortingTransitivityAddressFamilySeparationAndDedupe() {
        // M7: preferredTarget never substitutes another target; ChatGPT CN is not Google CN; partial Gemini+Google is rank 1.
        let chatCN = NodeTargetCheckRecord(target: .chatGPT, result: .regionRestricted("CN"), googleLocation: nil, observedIP: nil, checkedAt: Date(), elapsedMs: 100)
        #expect(!chatCN.isGoogleCN)
        let chatOK = NodeTargetCheckRecord(target: .chatGPT, result: .regionSupported("US"), googleLocation: nil, observedIP: nil, checkedAt: Date(), elapsedMs: 100)
        #expect(NodeTargetCheckRecord.resolvedRecord(from: [.chatGPT: chatOK], preferredTarget: .claude) == nil)
        let geminiPartial = NodeTargetCheckRecord(target: .geminiAndGoogle, result: .regionSupported("USA"), googleLocation: .timeout, observedIP: nil, checkedAt: Date(), elapsedMs: 100)
        #expect(!geminiPartial.isUnlocked && geminiPartial.sortRank == 1)

        // M8: BatchAIUnlockProbe.sortedItems is strictly transitive even when some latencies are missing.
        let unlockItems = [
            BatchUnlockNodeItem(nodeName: "A", orderIndex: 0, status: .completed(result: .regionSupported("US"), elapsedMs: 300)),
            BatchUnlockNodeItem(nodeName: "B", orderIndex: 1, status: .completed(result: .regionSupported("US"), elapsedMs: 100)),
            BatchUnlockNodeItem(nodeName: "C", orderIndex: 2, status: .completed(result: .regionSupported("US"), elapsedMs: 200)),
        ]
        let unlockSorted = BatchUnlockCandidateBuilder.sortedItems(unlockItems, latencies: ["A": 10, "B": 20])
        #expect(unlockSorted.map(\.nodeName) == ["A", "B", "C"])

        // Same source IPv4 vs IPv6 scores stay separated in riskScore sorting.
        let v4 = NodeIPQualityReport(primaryIP: "192.0.2.10", ipv4: "192.0.2.10", ipv6: nil, countryCode: "US", country: nil, region: nil, city: nil, asnNumber: "AS64500", asnOrg: nil, fraudScore: 20, purityTier: .low, ipType: .residential, ipOrigin: .native(country: "US"), riskFlags: [], source: .ipPure, scoreAddressFamily: .ipv4)
        let v6 = NodeIPQualityReport(primaryIP: "2001:db8::1", ipv4: nil, ipv6: "2001:db8::1", countryCode: "US", country: nil, region: nil, city: nil, asnNumber: "AS64500", asnOrg: nil, fraudScore: 5, purityTier: .veryClean, ipType: .residential, ipOrigin: .native(country: "US"), riskFlags: [], source: .ipPure, scoreAddressFamily: .ipv6)
        let familySorted = BatchIPQualityCandidateBuilder.sortedItems([
            .init(nodeName: "V6Node", orderIndex: 0, status: .completed(report: v6, elapsedMs: 100)),
            .init(nodeName: "V4Node", orderIndex: 1, status: .completed(report: v4, elapsedMs: 100)),
        ], sortBy: .riskScore)
        #expect(familySorted.map(\.nodeName) == ["V4Node", "V6Node"])

        // Pinned representatives stay stable during deduplication.
        let dupA = BatchIPQualityNodeItem(nodeName: "DupA", orderIndex: 0, status: .completed(report: v4, elapsedMs: 100))
        let dupB = BatchIPQualityNodeItem(nodeName: "DupB", orderIndex: 1, status: .completed(report: v4, elapsedMs: 100))
        let pinned = BatchIPQualityCandidateBuilder.deduplicatedItems([dupA, dupB], latencies: ["DupA": 200, "DupB": 20], pinnedRepresentatives: ["DupA"])
        #expect(pinned.map(\.nodeName) == ["DupA"])
    }

    @Test func fetchCoordinatorIsolatesWorkerProxyFailuresSupportsCancellationAndCachesBeforeRelease() async throws {
        // 1. Leader proxy failure must NOT poison sibling worker; sibling succeeds independently and caches.
        let coordinator = BatchIPQualityFetchCoordinator()
        let cache = BatchIPQualityCache()
        let leaderStarted = AsyncGate()
        let releaseLeader = AsyncGate()
        let sample = try #require(BatchIPQualityProbe.parseIPQuery(Data(#"{"ip":"192.0.2.55","risk":{"risk_score":10}}"#.utf8)))

        async let workerA: Result<NodeIPQualityReport, NodeIPQualityFailure> = coordinator.coalesceIPQuery(for: "192.0.2.55", cache: cache) {
            await leaderStarted.open()
            await releaseLeader.wait()
            return .failure(.proxyUnavailable)
        }
        await leaderStarted.wait()

        let workerBTask = Task {
            await coordinator.coalesceIPQuery(for: "192.0.2.55", cache: cache) {
                .success(sample)
            }
        }
        // Give workerB a brief yield to join the waiter map, then let leader fail.
        await Task.yield()
        await releaseLeader.open()

        let resultA = await workerA
        let resultB = await workerBTask.value
        #expect(resultA == .failure(.proxyUnavailable))
        #expect(resultB == .success(sample))
        #expect(await cache.cachedReport(for: "192.0.2.55")?.primaryIP == "192.0.2.55")

        // 2. Cancelling a waiter returns promptly while leader still finishes and populates cache.
        let coord2 = BatchIPQualityFetchCoordinator()
        let cache2 = BatchIPQualityCache()
        let gate2Started = AsyncGate()
        let gate2Release = AsyncGate()
        let sample2 = try #require(BatchIPQualityProbe.parseIPQuery(Data(#"{"ip":"192.0.2.56","risk":{"risk_score":12}}"#.utf8)))

        let leader2 = Task {
            await coord2.coalesceIPQuery(for: "192.0.2.56", cache: cache2) {
                await gate2Started.open()
                await gate2Release.wait()
                return .success(sample2)
            }
        }
        await gate2Started.wait()
        let cancelledWaiter = Task {
            await coord2.coalesceIPQuery(for: "192.0.2.56", cache: cache2) {
                Issue.record("Cancelled waiter should not invoke fallback operation")
                return .failure(.unreachable)
            }
        }
        await Task.yield()
        cancelledWaiter.cancel()
        let waiterResult = await cancelledWaiter.value
        #expect(waiterResult == .failure(.timeout))
        await gate2Release.open()
        #expect(await leader2.value == .success(sample2))
        #expect(await cache2.cachedReport(for: "192.0.2.56")?.primaryIP == "192.0.2.56")

        // 3. Per-source cooldown covers IPPure, IPQuery, and ipwho.is.
        await coord2.recordRateLimit(for: .ipWhoIs, retryAfterSeconds: 30)
        #expect(await coord2.isCoolingDown(.ipWhoIs))
        #expect(!(await coord2.isCoolingDown(.ipQuery)))
    }

    @Test @MainActor func providerDecodingCrossProviderDialerPartialRetryPruningAndRouteVerdicts() throws {
        let env = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore(detectedBinaryPath: "/fixture/mihomo"))
        defer { env.model.cancelPolling(); env.clean() }
        let model = env.model

        // M4: Decode dialer-proxy directly from provider JSON without manual proxyDialerProxies injection.
        let providerA = try JSONDecoder().decode(
            ProviderDetail.self,
            from: Data(#"{"updatedAt":"v1","proxies":[{"name":"Relay-A","type":"Shadowsocks","dialer-proxy":"Exit-B"}]}"#.utf8))
        let providerB = try JSONDecoder().decode(
            ProviderDetail.self,
            from: Data(#"{"updatedAt":"v1","proxies":[{"name":"Exit-B","type":"Trojan"}]}"#.utf8))
        #expect(providerA.proxies?.first?.dialerProxy == "Exit-B")
        model.proxyProvidersDetail = ["ProvA": providerA, "ProvB": providerB]

        let selection = BatchUnlockCandidateSelection(nodes: ["Relay-A"], skippedTimedOutCount: 0, skippedBuiltInCount: 0)
        let run = BatchIPQualityRun(model: model, source: .provider("ProvA"), selection: selection, skipTimedOut: true, includeIPv6: false)
        let reportJP = try #require(BatchIPQualityProbe.parseIPPure(Data(#"{"ip":"192.0.2.8","countryCode":"JP","fraudScore":8}"#.utf8)))
        model.ipQualityHistory.save([BatchIPQualityNodeItem(nodeName: "Relay-A", orderIndex: 0, status: .completed(report: reportJP, elapsedMs: 100))], for: run)

        let checkRecord = NodeTargetCheckRecord(target: .chatGPT, result: .regionSupported("JP"), googleLocation: nil, observedIP: "198.51.100.8", checkedAt: Date(), elapsedMs: 250)
        model.ipQualityHistory.saveTargetCheck(checkRecord, for: "Relay-A", in: run)
        let inspectionJP = NodeDeepInspectionReport(nodeName: "Relay-A", inspectedAt: Date(), primaryIPv4: "192.0.2.8", primaryIPv6: nil, alternateEgressIP: nil, providerEvidences: [], hasTypeConflict: false, hasGeoProviderConflict: false, rirBroadcastCountryMismatch: nil, ripestat: nil, ptrHostname: nil, dualStack: nil, stability: nil)
        model.ipQualityHistory.saveDeepInspection(inspectionJP, for: "Relay-A", in: run)

        // H3: Partial retry with changed exit IP invalidates stale targetChecks, deepInspections, and routeVerifications.
        let reportUS = try #require(BatchIPQualityProbe.parseIPPure(Data(#"{"ip":"198.51.100.99","countryCode":"US","fraudScore":10}"#.utf8)))
        model.ipQualityHistory.save([BatchIPQualityNodeItem(nodeName: "Relay-A", orderIndex: 0, status: .completed(report: reportUS, elapsedMs: 120))], for: run)
        let afterRetry = try #require(model.ipQualityHistory.lastCompleted(for: .provider("ProvA"), in: model))
        #expect(afterRetry.targetChecksByNode["Relay-A"] == nil)
        #expect(afterRetry.deepInspectionsByNode["Relay-A"] == nil)
        #expect(afterRetry.routeVerificationsByNode.isEmpty)
        #expect(run.isCurrent(in: model))

        // Updating ProvB invalidates ProvA's run through decoded dialer-proxy dependency.
        model.proxyProvidersDetail["ProvB"] = try JSONDecoder().decode(ProviderDetail.self, from: Data(#"{"updatedAt":"v2","proxies":[{"name":"Exit-B"}]}"#.utf8))
        #expect(!run.isCurrent(in: model))

        // M6: PostSwitchRouteVerification distinguishes dialError from confirmed match.
        let query = try #require(DomainRouteQuery.parse("chatgpt.com"))
        let matchedOK = PostSwitchRouteVerification(
            domain: "chatgpt.com",
            group: "AI",
            expectedNode: "Relay-A",
            outcome: .matched(DomainRouteResult(query: query, mode: .rule, ruleType: "DOMAIN-SUFFIX", rulePayload: "chatgpt.com", policy: "AI", chain: ["AI", "Relay-A"], finalNode: "Relay-A", finalNodeType: "Shadowsocks", dialError: nil)),
            verifiedAt: Date())
        let matchedDialErr = PostSwitchRouteVerification(
            domain: "chatgpt.com",
            group: "AI",
            expectedNode: "Relay-A",
            outcome: .matched(DomainRouteResult(query: query, mode: .rule, ruleType: "DOMAIN-SUFFIX", rulePayload: "chatgpt.com", policy: "AI", chain: ["AI", "Relay-A"], finalNode: "Relay-A", finalNodeType: "Shadowsocks", dialError: "i/o timeout")),
            verifiedAt: Date())
        #expect(matchedOK.verdict == .matchedSelectedNode && matchedOK.matchesExpectedNode)
        #expect(matchedDialErr.verdict == .matchedWithDialError("i/o timeout") && !matchedDialErr.matchesExpectedNode)
    }

    @Test func deepInspectionStabilityVerdictsSplitConflictSafetyAndStrictRedaction() async throws {
        // H5: 0 valid samples or 1 valid sample must NOT be marked stable.
        let allFailedStability = ExitStabilityReport(sampledAt: Date(), samples: [
            .init(sampleIndex: 1, ipv4: nil, ipv6: nil, countryCode: nil, asnNumber: nil),
            .init(sampleIndex: 2, ipv4: nil, ipv6: nil, countryCode: nil, asnNumber: nil),
            .init(sampleIndex: 3, ipv4: nil, ipv6: nil, countryCode: nil, asnNumber: nil),
        ])
        #expect(allFailedStability.verdict == .insufficientEvidence && !allFailedStability.isStable)

        let oneSuccessStability = ExitStabilityReport(sampledAt: Date(), samples: [
            .init(sampleIndex: 1, ipv4: "192.0.2.10", ipv6: nil, countryCode: "US", asnNumber: "AS64500"),
            .init(sampleIndex: 2, ipv4: nil, ipv6: nil, countryCode: nil, asnNumber: nil),
            .init(sampleIndex: 3, ipv4: nil, ipv6: nil, countryCode: nil, asnNumber: nil),
        ])
        #expect(oneSuccessStability.verdict == .insufficientEvidence && !oneSuccessStability.isStable)

        // Any failed sample makes the report insufficient evidence, even if the surviving samples differ.
        let partialChangedStability = ExitStabilityReport(sampledAt: Date(), samples: [
            .init(sampleIndex: 1, ipv4: "192.0.2.10", ipv6: nil, countryCode: "US", asnNumber: "AS64500"),
            .init(sampleIndex: 2, ipv4: "192.0.2.11", ipv6: nil, countryCode: "US", asnNumber: "AS64500"),
            .init(sampleIndex: 3, ipv4: nil, ipv6: nil, countryCode: nil, asnNumber: nil),
        ])
        #expect(partialChangedStability.verdict == .insufficientEvidence)

        // M9: Dual-stack with missing attributes is .insufficientEvidence, not .consistent.
        let emptyDual = DualStackComparison(ipv4: "192.0.2.10", ipv4Country: nil, ipv4ASN: nil, ipv4Type: .unknown, ipv6: "2001:db8::1", ipv6Country: nil, ipv6ASN: nil, ipv6Type: .unknown)
        #expect(emptyDual.verdict == .insufficientEvidence)

        // M9: Split egress (different observedIPs) does not trigger same-IP provider type conflict.
        let splitEvidences = [
            ProviderEvidenceItem(sourceName: "IPPure", observedIP: "104.28.0.1", countryCode: "US", ipType: .hosting, scoreText: "50/100", riskFlags: [.datacenter], asnNumber: "AS13335", asnOrg: "CF", isSplitFromReference: true),
            ProviderEvidenceItem(sourceName: "IPQuery", observedIP: "192.0.2.10", countryCode: "JP", ipType: .residential, scoreText: "5/100", riskFlags: [], asnNumber: "AS64500", asnOrg: "Home"),
        ]
        #expect(!NodeDeepInspectionProbe.detectTypeConflict(evidences: splitEvidences, forIP: "192.0.2.10"))
        #expect(!NodeDeepInspectionProbe.detectGeoProviderConflict(evidences: splitEvidences, forIP: "192.0.2.10"))
        #expect(NodeDeepInspectionProbe.detectRIRBroadcastMismatch(evidences: splitEvidences, forIP: "192.0.2.10", rirCountry: "JP") == nil)

        // RIR broadcast country mismatch is separated from true multi-source geo conflict.
        let consistentJP = [
            ProviderEvidenceItem(sourceName: "IPPure", observedIP: "192.0.2.10", countryCode: "JP", ipType: .hosting, scoreText: "12/100", riskFlags: [], asnNumber: "AS64500", asnOrg: "AWS"),
            ProviderEvidenceItem(sourceName: "IPQuery", observedIP: "192.0.2.10", countryCode: "JP", ipType: .hosting, scoreText: "15/100", riskFlags: [], asnNumber: "AS64500", asnOrg: "AWS"),
        ]
        #expect(!NodeDeepInspectionProbe.detectGeoProviderConflict(evidences: consistentJP, forIP: "192.0.2.10"))
        let mismatch = NodeDeepInspectionProbe.detectRIRBroadcastMismatch(evidences: consistentJP, forIP: "192.0.2.10", rirCountry: "US")
        #expect(mismatch == RIRBroadcastCountryMismatch(rirCountry: "US", geoCountry: "JP"))

        let conflictingGeo = [
            ProviderEvidenceItem(sourceName: "IPPure", observedIP: "192.0.2.10", countryCode: "JP", ipType: .residential, scoreText: "12/100", riskFlags: [], asnNumber: "AS64500", asnOrg: "ISP"),
            ProviderEvidenceItem(sourceName: "ipwho.is", observedIP: "192.0.2.10", countryCode: "US", ipType: .isp, scoreText: nil, riskFlags: [], asnNumber: "AS64500", asnOrg: "ISP"),
        ]
        #expect(NodeDeepInspectionProbe.detectGeoProviderConflict(evidences: conflictingGeo, forIP: "192.0.2.10"))
        #expect(NodeDeepInspectionProbe.detectRIRBroadcastMismatch(evidences: conflictingGeo, forIP: "192.0.2.10", rirCountry: "US") == nil)

        // H5: Total inspection failure returns explicit error instead of empty success.
        let proxy = try #require(URL(string: "http://127.0.0.1:59302"))
        let failedInspect = await NodeDeepInspectionProbe.inspectOverProxy(nodeName: "DeadNode", proxy: proxy, includeIPv6: false) { _, _, _ in
            throw URLError(.timedOut)
        }
        guard case .failure(NodeDeepInspectionError.noEgressObserved) = failedInspect else {
            Issue.record("Expected explicit noEgressObserved failure")
            return
        }

        // H4: Redacted summary never leaks node names, full IPs, raw PTRs, /32 or /128 prefixes, or proxy chain names.
        let query = try #require(DomainRouteQuery.parse("chatgpt.com"))
        let route = PostSwitchRouteVerification(
            domain: "chatgpt.com",
            group: "PrivateGroupSecret",
            expectedNode: "user123@192.0.2.10-home",
            outcome: .matched(DomainRouteResult(query: query, mode: .rule, ruleType: "DOMAIN-SUFFIX", rulePayload: "secret-rule.internal", policy: "PrivateGroupSecret", chain: ["PrivateGroupSecret", "user123@192.0.2.10-home"], finalNode: "user123@192.0.2.10-home", finalNodeType: "VMess", dialError: nil)),
            verifiedAt: Date())
        let sensitiveReport = NodeDeepInspectionReport(
            nodeName: "user123@192.0.2.10-home",
            inspectedAt: Date(),
            primaryIPv4: "192.0.2.10",
            primaryIPv6: "2001:db8:85a3:1::9999",
            alternateEgressIP: "198.51.100.42",
            providerEvidences: [],
            hasTypeConflict: false,
            hasGeoProviderConflict: false,
            rirBroadcastCountryMismatch: nil,
            ripestat: RIPEstatOwnershipInfo(ip: "192.0.2.10", announcedPrefix: "192.0.2.10/32", originASNs: ["AS64500"], holder: "SECRET-HOLDER", rirCountry: "US", rir: "ARIN"),
            ptrHostname: "cpe-192-0-2-10.secret-isp.example",
            dualStack: nil,
            stability: nil)
        let summary = sensitiveReport.redactedSummary(routeVerification: route)
        #expect(summary.contains("192.0.2.x"))
        #expect(summary.contains("192.0.2.0/24 (capped)"))
        #expect(summary.contains("present (redacted)"))
        #expect(summary.contains("matched-selected-node"))
        for forbidden in ["192.0.2.10", "198.51.100.42", "9999", "user123", "cpe-192-0-2-10", "secret-isp.example", "PrivateGroupSecret", "secret-rule.internal", "SECRET-HOLDER"] {
            #expect(!summary.contains(forbidden))
        }
        #expect(NodeDeepInspectionReport.redactIP("not-an-ip") == "[redacted]")
        #expect(NodeDeepInspectionReport.redactPrefix("2001:db8:85a3:1::9999/128") == "2001:db8:85a3::/48 (capped)")
        #expect(!NodeDeepInspectionProbe.isValidCIDROrIP("192.0.2.0/24&injected=1"))
    }
}
