import Foundation
import Testing
import Yams

@testable import MihoLens

struct BatchAIUnlockTests {
    @MainActor @Test func stoppedProbeCannotUpdateOrFinishItsReplacement() {
        var run = BatchProbeRunID()
        let first = run.renew()
        var events: [String] = []
        run.ifCurrent(first) { events.append("first") }
        run.renew()
        run.ifCurrent(first) { events.append("late progress") }
        let second = run.renew()
        var activeTask: UUID? = second
        for callback in ["progress", "completion", "cancellation", "error"] {
            run.ifCurrent(first) {
                events.append(callback)
                activeTask = nil
            }
        }
        run.ifCurrent(second) { events.append("second") }
        #expect(events == ["first", "second"])
        #expect(activeTask == second)
    }

    @Test func candidateBuilderSkipsBuiltInAndTimedOutNodesPreservingOrder() {
        let raw = [
            "DIRECT",
            "JP-01",
            "REJECT",
            "JP-02",
            "JP-01", // duplicate
            "JP-03-Dead",
            "reject-drop",
            "PASS",
            "COMPATIBLE",
            "JP-04",
        ]
        let selection = BatchUnlockCandidateBuilder.candidates(
            from: raw,
            timedOutNodes: ["JP-03-Dead"],
            skipTimedOut: true)

        #expect(selection.nodes == ["JP-01", "JP-02", "JP-04"])
        #expect(selection.skippedTimedOutCount == 1)
        #expect(selection.skippedBuiltInCount == 5)

        let includeTimedOut = BatchUnlockCandidateBuilder.candidates(
            from: raw,
            timedOutNodes: ["JP-03-Dead"],
            skipTimedOut: false)
        #expect(includeTimedOut.nodes == ["JP-01", "JP-02", "JP-03-Dead", "JP-04"])
        #expect(includeTimedOut.skippedTimedOutCount == 0)
    }

    @Test func sortedItemsAndFiltersPrioritizeUnlockedFastestFirst() {
        let items: [BatchUnlockNodeItem] = [
            .init(nodeName: "JP-Pending", orderIndex: 0, status: .pending),
            .init(nodeName: "JP-Timeout", orderIndex: 1, status: .completed(result: .timeout, googleLocation: .timeout, elapsedMs: 5000)),
            .init(nodeName: "JP-SlowOK", orderIndex: 2, status: .completed(result: .regionSupported("JPN"), googleLocation: .regionSupported("JP"), elapsedMs: 650)),
            .init(nodeName: "HK-CleanRestricted", orderIndex: 3, status: .completed(result: .regionRestricted("HKG"), googleLocation: .regionSupported("HK"), elapsedMs: 200)),
            .init(nodeName: "JP-FastOK", orderIndex: 4, status: .completed(result: .regionSupported("JPN"), googleLocation: .regionSupported("JP"), elapsedMs: 280)),
            .init(nodeName: "JP-Checking", orderIndex: 5, status: .checking),
            .init(nodeName: "JP-Unknown", orderIndex: 6, status: .completed(result: .indeterminate, googleLocation: .regionSupported("JP"), elapsedMs: 400)),
            .init(nodeName: "US-GoogleCN", orderIndex: 7, status: .completed(result: .regionSupported("USA"), googleLocation: .regionRestricted("CN"), elapsedMs: 180)),
        ]

        let sorted = BatchUnlockCandidateBuilder.sortedItems(items)
        #expect(sorted.map(\.nodeName) == [
            "JP-FastOK",
            "JP-SlowOK",
            "JP-Checking",
            "JP-Unknown",
            "HK-CleanRestricted",
            "US-GoogleCN",
            "JP-Timeout",
            "JP-Pending",
        ])

        #expect(BatchUnlockCandidateBuilder.unlockedNodeNames(from: items) == ["JP-FastOK", "JP-SlowOK"])
        #expect(items.filter { BatchUnlockFilter.unlocked.matches($0.status, target: .geminiAndGoogle) }.count == 2)
        #expect(items.filter { BatchUnlockFilter.googleCN.matches($0.status, target: .geminiAndGoogle) }.count == 1)
        #expect(items.filter { BatchUnlockFilter.restricted.matches($0.status, target: .geminiAndGoogle) }.count == 1)
        #expect(items.filter { BatchUnlockFilter.failed.matches($0.status, target: .geminiAndGoogle) }.count == 2)
    }

    @Test func googleLocationEvaluationDetectsCNRedirectionAndCleanRegions() {
        let cnByGoogleCNLink = GeminiPage(
            url: URL(string: "https://www.youtube.com/premium")!,
            status: 200,
            contentType: "text/html; charset=utf-8",
            html: #"<html><body><a href="https://www.google.cn/">CN</a></body></html>"#)
        #expect(GoogleLocationEvaluation(page: cnByGoogleCNLink).regionResult == .regionRestricted("CN"))

        let cnByGL = GeminiPage(
            url: URL(string: "https://www.youtube.com/premium")!,
            status: 200,
            contentType: "text/html; charset=utf-8",
            html: #"<html><script>ytcfg.set({"INNERTUBE_CONTEXT_GL":"CN"});</script></html>"#)
        #expect(GoogleLocationEvaluation(page: cnByGL).regionResult == .regionRestricted("CN"))

        let cnByHostRedirect = GeminiPage(
            url: URL(string: "https://www.google.cn/sorry/index")!,
            status: 200,
            contentType: "text/html",
            html: "<html></html>")
        #expect(GoogleLocationEvaluation(page: cnByHostRedirect).regionResult == .regionRestricted("CN"))

        let cleanHK = GeminiPage(
            url: URL(string: "https://www.youtube.com/premium")!,
            status: 200,
            contentType: "text/html; charset=utf-8",
            html: #"<html><script>ytcfg.set({"INNERTUBE_CONTEXT_GL":"HK","contentRegion":"HK"});</script><body>ad-free</body></html>"#)
        #expect(GoogleLocationEvaluation(page: cleanHK).regionResult == .regionSupported("HK"))

        let cleanJP = GeminiPage(
            url: URL(string: "https://www.youtube.com/premium")!,
            status: 200,
            contentType: "text/html; charset=utf-8",
            html: #"<html><script>{"contentRegion":"JP"}</script></html>"#)
        #expect(GoogleLocationEvaluation(page: cleanJP).regionResult == .regionSupported("JP"))

        let consentWall = GeminiPage(
            url: URL(string: "https://consent.youtube.com/m")!,
            status: 200,
            contentType: "text/html; charset=utf-8",
            html: #"<html><body>Before you continue to YouTube</body></html>"#)
        #expect(GoogleLocationEvaluation(page: consentWall).regionResult == .unconfirmed(.verification))
    }

    @Test func googleGeoFallbackDoesNotConfusePremiumAvailabilityWithCN() async throws {
        let proxy = try #require(URL(string: "http://127.0.0.1:58000"))
        for (body, expected) in [(#"{"countryCode":"jp"}"#, SiteCheckResult.regionSupported("JP")),
                                 (#"{\"INNERTUBE_CONTEXT_GL\":\"CN\"}"#, .regionRestricted("CN")),
                                 (#"{"contentRegion":"KR","INNERTUBE_CONTEXT_GL":"CN"}"#, .unconfirmed(.conflicting)),
                                 ("Verify you are human", .unconfirmed(.verification)), ("", .unconfirmed(.missingRegion))] {
            let result = await GeminiRegionProbe.checkGoogleLocation(proxy: proxy) { usedProxy, target in
                #expect(usedProxy == proxy)
                #expect([GeminiRegionProbe.googleLocationURL, "https://www.youtube.com/"].contains(target))
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "text/html",
                                  html: target == GeminiRegionProbe.googleLocationURL ? "Premium is not available in your country" : body)
            }
            #expect(result == expected)
        }
    }

    @Test func geminiChinaWithUSGoogleIsRestrictedWithoutCountingAsGoogleCN() async throws {
        let proxy = try #require(URL(string: "http://127.0.0.1:58123"))
        let outcome = await BatchAIUnlockTarget.geminiAndGoogle.checkOutcome(proxy: proxy) { _, target in
            let html = target == GeminiRegionProbe.url ? #"[45631641,null,false,2,1,200,"CHN"]"# : #"{"INNERTUBE_CONTEXT_GL":"US"}"#
            return GeminiPage(url: URL(string: target)!, status: 200, contentType: "text/html", html: html)
        }
        #expect(outcome.result == .regionRestricted("CHN"))
        #expect(outcome.googleLocation == .regionSupported("US"))
        let status = BatchUnlockStatus.completed(result: outcome.result, googleLocation: outcome.googleLocation, elapsedMs: 100)
        #expect(BatchUnlockFilter.restricted.matches(status))
        #expect(!status.isGoogleCN && !status.isUnlocked && !status.isFailureOrIndeterminate)
        let items = [BatchUnlockNodeItem(nodeName: "Mixed", orderIndex: 0, status: status)]
        #expect(BatchUnlockCandidateBuilder.unlockedNodeNames(from: items).isEmpty)
        let group = ProxyGroup(name: "AI", type: "Selector", all: ["Mixed"])
        #expect(BatchUnlockDestination.choices(groups: [group], source: .group("AI"), providers: [:], items: items).isEmpty)
    }

    @Test func providerVersionsInvalidateSameNameResultsForSelectionAndRetry() throws {
        let original = Data(#"{"A":{"updatedAt":"first","proxies":[{"name":"US-01"}]},"B":{"updatedAt":"second"}}"#.utf8)
        var providers = try JSONDecoder().decode([String: ProviderDetail].self, from: original)
        let provider = BatchUnlockProviderSnapshot(source: .provider("A"), providers: providers)
        let group = BatchUnlockProviderSnapshot(source: .group("AI"), providers: providers)
        #expect(provider.matches(providers) && group.matches(providers))
        providers["B"] = nil
        #expect(provider.matches(providers) && !group.matches(providers))
        providers = try JSONDecoder().decode([String: ProviderDetail].self, from: original)
        providers["A"] = try JSONDecoder().decode(ProviderDetail.self, from:
            Data(#"{"updatedAt":"third","proxies":[{"name":"US-01"}]}"#.utf8))
        #expect(!provider.matches(providers) && !group.matches(providers))
        providers["A"] = nil
        #expect(!provider.matches(providers))
    }

    @Test func jointCheckRequiresConfirmedGeoBeforeCopyRetryOrSelection() throws {
        let confirmed = BatchUnlockStatus.completed(result: .regionSupported("JPN"), googleLocation: .regionSupported("JP"), elapsedMs: 200)
        var items = [BatchUnlockNodeItem(nodeName: "JP", orderIndex: 0, status: confirmed),
                     BatchUnlockNodeItem(nodeName: "Duplicate", orderIndex: 1, status: confirmed),
                     BatchUnlockNodeItem(nodeName: "CN", orderIndex: 2, status: .completed(result: .regionSupported("USA"), googleLocation: .regionRestricted("CN"), elapsedMs: 10))]
        for issue in [SiteCheckResult.indeterminate, .unconfirmed(.missingRegion), .timeout, .unreachable, .regionRestricted(nil)] {
            let status = BatchUnlockStatus.completed(result: .regionSupported("USA"), googleLocation: issue, elapsedMs: 1)
            #expect(!status.isUnlocked && status.isFailureOrIndeterminate && status.sortTier > confirmed.sortTier)
            items.append(.init(nodeName: "Unknown-\(items.count)", orderIndex: items.count, status: status))
        }
        #expect(BatchUnlockCandidateBuilder.unlockedNodeNames(from: items) == ["JP", "Duplicate"])
        #expect(BatchUnlockCandidateBuilder.retryNodes(from: items, candidates: ["JP", "CN", "Unknown-3", "New"]) == ["Unknown-3"])
        let groups = [ProxyGroup(name: "AI", type: "Selector", now: "DIRECT", all: items.map(\.nodeName)),
                      ProxyGroup(name: "Auto", type: "URLTest", all: ["JP"]), ProxyGroup(name: "Other", type: "select", all: ["CN"])]
        let data = Data(#"{"first":{"proxies":[{"name":"JP"},{"name":"Duplicate"}]},"second":{"proxies":[{"name":"Duplicate"}]}}"#.utf8)
        let providers = try JSONDecoder().decode([String: ProviderDetail].self, from: data)
        let choices = BatchUnlockDestination.choices(groups: groups, source: .provider("first"), providers: providers, items: items)
        #expect(choices.map(\.id) == ["AI"])
        #expect(choices.first?.eligible == ["JP"])
        #expect(BatchUnlockDestination.choices(groups: groups, source: .group("Missing"), providers: providers, items: items).isEmpty)
        #expect(BatchUnlockDestination.choices(groups: groups, source: .group("Auto"), providers: providers, items: items).first?.eligible == ["JP"])
    }

    @Test func buildProbeConfigStripsMainPortsAndTunAndInjectsWorkerListeners() throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("miholens-batch-cfg-\(UUID().uuidString)", isDirectory: true)
        let homeDir = rootDir.appendingPathComponent("home", isDirectory: true)
        let tempDir = rootDir.appendingPathComponent("probe", isDirectory: true)
        try FileManager.default.createDirectory(at: homeDir.appendingPathComponent("providers"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let providerCache = homeDir.appendingPathComponent("providers/jp.yaml")
        try Data("proxies:\n  - {name: JP-Sub-1, type: direct}\n".utf8).write(to: providerCache)

        let sourceYAML = """
        mixed-port: 7890
        port: 7891
        socks-port: 7892
        redir-port: 7893
        tproxy-port: 7894
        external-controller: 127.0.0.1:9090
        tun:
          enable: true
          stack: system
        listeners:
          - name: user-listener
            type: http
            port: 10809
        proxies:
          - name: JP-Direct
            type: direct
        proxy-providers:
          JPSub:
            type: http
            url: https://example.com/jp.yaml
            path: ./providers/jp.yaml
            interval: 3600
            health-check:
              enable: true
              url: https://www.gstatic.com/generate_204
              interval: 300
        proxy-groups:
          - name: jp-manual
            type: select
            proxies:
              - JP-Direct
              - DIRECT
            use:
              - JPSub
        rules:
          - MATCH,jp-manual
        """

        let prepared = try BatchAIUnlockProbe.buildProbeConfig(
            configData: Data(sourceYAML.utf8),
            home: homeDir,
            tempDirectory: tempDir,
            selectedNodes: ["jp-manual": "DIRECT"],
            workerCount: 3,
            secret: "probe-secret")

        #expect(prepared.expectedProviders == ["JPSub"])
        #expect(prepared.workerSpecs.count == 3)

        let composed = try Yams.compose(yaml: prepared.yaml)
        let parsed = try #require(composed)
        #expect(parsed["mixed-port"] == nil)
        #expect(parsed["port"] == nil)
        #expect(parsed["socks-port"] == nil)
        #expect(parsed["redir-port"] == nil)
        #expect(parsed["tproxy-port"] == nil)
        #expect(parsed["tun"] == nil)
        #expect(parsed["external-controller"]?.string == "127.0.0.1:0")
        #expect(parsed["secret"]?.string == "probe-secret")

        let listeners = try #require(parsed["listeners"]?.array())
        #expect(listeners.count == 3)
        for (idx, listener) in listeners.enumerated() {
            #expect(listener["name"]?.string == "cb-unlock-\(idx)")
            #expect(listener["type"]?.string == "http")
            #expect(listener["listen"]?.string == "127.0.0.1")
            #expect(listener["port"]?.int == 0)
            #expect(listener["proxy"]?.string == "__miholens_unlock_\(idx)")
        }

        let copiedProvider = tempDir.appendingPathComponent("provider-0.yaml")
        #expect(FileManager.default.fileExists(atPath: copiedProvider.path))
        let providerNode = try #require(parsed["proxy-providers"]?["JPSub"])
        #expect(providerNode["path"]?.string == "provider-0.yaml")
        #expect(providerNode["interval"]?.int == 0)
        #expect(providerNode["health-check"]?["enable"]?.bool == false)

        let groups = try #require(parsed["proxy-groups"]?.array())
        let manual = try #require(groups.first { $0["name"]?.string == "jp-manual" })
        #expect(manual["proxies"]?.array().first?.string == "DIRECT")
        let worker0 = try #require(groups.first { $0["name"]?.string == "__miholens_unlock_0" })
        #expect(worker0["include-all"]?.bool == true)
        #expect(worker0["proxies"]?.array().compactMap(\.string).contains("jp-manual") == true)
    }

    @Test func buildProbeConfigScopesWorkersToRequestedProvider() throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("miholens-batch-prov-\(UUID().uuidString)", isDirectory: true)
        let homeDir = rootDir.appendingPathComponent("home", isDirectory: true)
        let tempDir = rootDir.appendingPathComponent("probe", isDirectory: true)
        try FileManager.default.createDirectory(at: homeDir.appendingPathComponent("providers"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        try Data("proxies:\n  - {name: CX-HK-01, type: direct}\n".utf8)
            .write(to: homeDir.appendingPathComponent("providers/cx.yaml"))
        try Data("proxies:\n  - {name: Other-01, type: direct}\n".utf8)
            .write(to: homeDir.appendingPathComponent("providers/other.yaml"))

        let sourceYAML = """
        proxy-providers:
          cx:
            type: http
            url: https://example.com/cx.yaml
            path: ./providers/cx.yaml
          other:
            type: http
            url: https://example.com/other.yaml
            path: ./providers/other.yaml
        proxy-groups:
          - name: manual
            type: select
            use: [cx, other]
        rules:
          - MATCH,manual
        """

        let prepared = try BatchAIUnlockProbe.buildProbeConfig(
            configData: Data(sourceYAML.utf8),
            home: homeDir,
            tempDirectory: tempDir,
            selectedNodes: [:],
            workerCount: 2,
            secret: "probe-secret",
            providerName: "cx")

        #expect(prepared.expectedProviders == ["cx"])
        let parsed = try #require(try Yams.compose(yaml: prepared.yaml))
        let groups = try #require(parsed["proxy-groups"]?.array())
        let worker0 = try #require(groups.first { $0["name"]?.string == "__miholens_unlock_0" })
        #expect(worker0["include-all"] == nil)
        #expect(worker0["use"]?.array().compactMap(\.string) == ["cx"])
        #expect(worker0["proxies"]?.array().compactMap(\.string) == ["DIRECT"])
    }

    @Test func parseLogPortsExtractsControllerAndWorkerListeners() {
        let log = """
        time="2026-12-02T21:36:56+08:00" level=info msg="RESTful API listening at: 127.0.0.1:57723"
        time="2026-12-02T21:36:56+08:00" level=info msg="HTTP[cb-unlock-0] proxy listening at: 127.0.0.1:57724"
        time="2026-12-02T21:36:56+08:00" level=info msg="HTTP[cb-unlock-1] proxy listening at: 127.0.0.1:57725"
        """
        #expect(BatchAIUnlockProbe.parseControllerPort(from: log) == 57723)
        #expect(BatchAIUnlockProbe.parseListenerPort(named: "cb-unlock-0", from: log) == 57724)
        #expect(BatchAIUnlockProbe.parseListenerPort(named: "cb-unlock-1", from: log) == 57725)
        #expect(BatchAIUnlockProbe.parseListenerPort(named: "cb-unlock-2", from: log) == nil)
    }

    @Test func batchTargetsDispatchGeminiChatGPTAndClaudeUsingExplicitProxy() async throws {
        let proxy = try #require(URL(string: "http://127.0.0.1:58000"))

        let dualOutcome = await BatchAIUnlockTarget.geminiAndGoogle.checkOutcome(proxy: proxy) { usedProxy, target in
            #expect(usedProxy == proxy)
            if target == GeminiRegionProbe.googleLocationURL {
                return GeminiPage(
                    url: URL(string: target)!,
                    status: 200,
                    contentType: "text/html; charset=utf-8",
                    html: #"<html><script>ytcfg.set({"INNERTUBE_CONTEXT_GL":"JP"});</script></html>"#)
            }
            #expect(target == GeminiRegionProbe.url)
            return GeminiPage(
                url: URL(string: "https://gemini.google.com/app")!,
                status: 200,
                contentType: "text/html; charset=utf-8",
                html: #"<html><script>window.WIZ=[,2,1,200,"JPN",45631641,null,true]</script><body>Gemini</body></html>"#)
        }
        #expect(dualOutcome.result == .regionSupported("JPN"))
        #expect(dualOutcome.googleLocation == .regionSupported("JP"))

        let googleCNResult = await BatchAIUnlockTarget.googleLocation.check(proxy: proxy) { usedProxy, target in
            #expect(usedProxy == proxy)
            #expect(target == GeminiRegionProbe.googleLocationURL)
            return GeminiPage(
                url: URL(string: target)!,
                status: 200,
                contentType: "text/html; charset=utf-8",
                html: #"<html><body>redirect to www.google.cn</body></html>"#)
        }
        #expect(googleCNResult == .regionRestricted("CN"))

        let chatGPTResult = await BatchAIUnlockTarget.chatGPT.check(proxy: proxy) { usedProxy, target in
            #expect(usedProxy == proxy)
            if target == GeminiRegionProbe.chatGPTTraceURL {
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "text/plain", html: "loc=JP\n")
            }
            return GeminiPage(
                url: URL(string: "https://chatgpt.com/")!,
                status: 200,
                contentType: "text/html",
                html: "<html><body>Welcome to ChatGPT</body></html>")
        }
        #expect(chatGPTResult == .regionSupported("JP"))

        let claudeResult = await BatchAIUnlockTarget.claude.check(proxy: proxy) { usedProxy, target in
            #expect(usedProxy == proxy)
            if target == NetworkDiagnosticsProbe.claudeTraceURL {
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "text/plain", html: "loc=HK\n")
            }
            return GeminiPage(
                url: URL(string: "https://claude.ai/")!,
                status: 200,
                contentType: "text/html",
                html: "<html><body>Claude is currently unavailable in your region</body></html>")
        }
        #expect(claudeResult == .regionRestricted("HK"))
    }

    @Test func networkCheckSessionKeepsTabsAndProtectsRunningBatch() {
        var session = NetworkCheckSession(context: .current)
        #expect(session.tab == .current)
        #expect(session.initialSource == nil)
        #expect(session.openedTabs == [.current])

        session.findNodes(for: .chatGPT)
        #expect(session.tab == .batch)
        #expect(session.target == .chatGPT)
        #expect(!session.isBatchRunning)
        session.isBatchRunning = true
        session.tab = .current
        #expect(session.openedTabs == [.current, .batch])
        #expect(!session.canSelect(.claude))
        session.findNodes(for: .claude)
        #expect(session.tab == .current)
        #expect(session.target == .chatGPT)
        session.findNodes(for: .chatGPT)
        #expect(session.tab == .batch)
        #expect(session.isBatchRunning)
        session.isBatchRunning = false
        session.findNodes(for: .claude)
        #expect(session.target == .claude)
    }

    @Test func restrictedAndUnconfirmedRegionChecksOfferBatchUnlock() {
        #expect(ReachabilitySite.gemini.batchTarget(for: .unconfirmed(.missingRegion)) == .geminiAndGoogle)
        #expect(ReachabilitySite.gemini.batchTarget(for: .regionRestricted(nil)) == .geminiAndGoogle)
        #expect(ReachabilitySite.chatGPTRegion.batchTarget(for: .regionRestricted("HK")) == .chatGPT)
        #expect(ReachabilitySite.claudeRegion.batchTarget(for: .regionRestricted("HK")) == .claude)
        #expect(ReachabilitySite.chatGPT.batchTarget(for: .regionRestricted(nil)) == nil)
        for site in ReachabilitySite.allCases {
            #expect(site.batchTarget(for: .regionSupported("JP")) == nil)
            #expect(site.batchTarget(for: .indeterminate) == nil)
            #expect(site.batchTarget(for: .timeout) == nil)
        }
    }

    @MainActor
    @Test func networkCheckSheetGuardsOutsideClickDismissalAndClearsWithPresentation() throws {
        let env = try NativeRuleTestEnvironment()
        defer { env.clean() }
        let model = env.model
        #expect(!model.hasPresentedSheetContext)

        model.networkCheckContext = .current
        #expect(model.hasPresentedSheetContext)
        model.clearProxyPresentation()
        #expect(model.networkCheckContext == nil)
        #expect(!model.hasPresentedSheetContext)

        for source in [BatchUnlockSource.group("jp-manual"), .provider("cx")] {
            model.networkCheckContext = .batch(source)
            #expect(model.hasPresentedSheetContext)
            let session = NetworkCheckSession(context: try #require(model.networkCheckContext))
            #expect(session.tab == .batch)
            #expect(session.initialSource == source)
            #expect(session.target == .geminiAndGoogle)
            model.clearProxyPresentation()
            #expect(model.networkCheckContext == nil)
            #expect(!model.hasPresentedSheetContext)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"] != nil))
    func realCoreBatchStopsOnlyForStalledProgressOrCancellation() async throws {
        let binary = try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"])
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("miholens-batch-timeout-\(UUID())")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let data = Data("proxies:\n  - { name: Stub, type: direct }\nrules:\n  - MATCH,DIRECT\n".utf8)
        let probe = BatchAIUnlockProbe(binary: binary, home: home, inactivityTimeout: .milliseconds(650))
        let started = ContinuousClock.now
        await #expect(throws: BatchAIUnlockError.probeStalled) {
            try await probe.run(configData: data, nodes: ["Stub"], target: .googleLocation, fetch: { _, _ in
                try await Task.sleep(for: .seconds(6))
                throw URLError(.timedOut)
            }, onEvent: { _ in })
        }
        #expect(ContinuousClock.now - started < .seconds(5))

        // Total time exceeds the idle limit; each result independently advances the deadline.
        let progressStarted = ContinuousClock.now
        try await probe.run(configData: data, nodes: Array(repeating: "Stub", count: 4),
                            target: .googleLocation, concurrency: 1, fetch: { _, _ in
            try await Task.sleep(for: .milliseconds(225))
            throw URLError(.timedOut)
        }, onEvent: { _ in })
        #expect(ContinuousClock.now - progressStarted > .milliseconds(650))

        let (events, stream) = AsyncStream<Void>.makeStream()
        let task = Task {
            defer { stream.finish() }
            try await probe.run(configData: data, nodes: ["Stub"], target: .googleLocation, fetch: { _, _ in
                stream.yield()
                try await Task.sleep(for: .seconds(6))
                throw URLError(.timedOut)
            }, onEvent: { _ in })
        }
        for await _ in events { task.cancel(); break }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"] != nil))
    func realCoreBatchProbeStreamsPerNodeResultsAndCleansUp() async throws {
        let binary = try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"])
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("miholens-batch-real-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let providerFile = home.appendingPathComponent("jp-provider.yaml")
        try Data("""
        proxies:
          - name: JP-Prov-1
            type: direct
          - name: JP-Prov-2
            type: direct
        """.utf8).write(to: providerFile)

        let yaml = """
        mixed-port: 7890
        external-controller: 127.0.0.1:9090
        proxies:
          - name: JP-Inline-1
            type: direct
        proxy-providers:
          JPProv:
            type: file
            path: ./jp-provider.yaml
        proxy-groups:
          - name: jp-manual
            type: select
            proxies:
              - JP-Inline-1
            use:
              - JPProv
        rules:
          - MATCH,DIRECT
        """

        let probe = BatchAIUnlockProbe(binary: binary, home: home)
        actor Collector {
            var events: [BatchAIUnlockEvent] = []
            var seenPorts: Set<Int> = []
            func append(_ event: BatchAIUnlockEvent) { self.events.append(event) }
            func recordPort(_ port: Int) { self.seenPorts.insert(port) }
        }
        let collector = Collector()

        try await probe.run(
            configData: Data(yaml.utf8),
            nodes: ["JP-Prov-1", "JP-Prov-2"],
            target: .geminiAndGoogle,
            selectedNodes: ["jp-manual": "JP-Inline-1"],
            providerName: "JPProv",
            concurrency: 2,
            fetch: { proxy, target in
                if let port = proxy.port {
                    await collector.recordPort(port)
                }
                if target == GeminiRegionProbe.googleLocationURL {
                    return GeminiPage(
                        url: URL(string: target)!,
                        status: 200,
                        contentType: "text/html; charset=utf-8",
                        html: #"<html><script>ytcfg.set({"INNERTUBE_CONTEXT_GL":"JP"});</script></html>"#)
                }
                return GeminiPage(
                    url: URL(string: "https://gemini.google.com/app")!,
                    status: 200,
                    contentType: "text/html; charset=utf-8",
                    html: #"<html><script>window.WIZ=[,2,1,200,"JPN",45631641,null,true]</script><body>Gemini</body></html>"#)
            },
            onEvent: { event in
                await collector.append(event)
            })

        let events = await collector.events
        let seenPorts = await collector.seenPorts
        #expect(events.contains(.startingCore))
        #expect(events.contains(.running(workerCount: 2)))
        let completedNodes = Set(events.compactMap { event -> String? in
            if case let .nodeCompleted(name, result, googleLocation, _) = event {
                #expect(result == .regionSupported("JPN"))
                #expect(googleLocation == .regionSupported("JP"))
                return name
            }
            return nil
        })
        #expect(completedNodes == ["JP-Prov-1", "JP-Prov-2"])
        #expect(!seenPorts.isEmpty)
        #expect(!seenPorts.contains(7890))
    }
}
