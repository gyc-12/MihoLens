import Darwin
import Foundation
import Testing

@testable import MihoLens

struct DomainRouteUnitTests {
    @Test
    func queryParsingNormalizesDomainsURLsPortsAndRejectsInvalidInput() {
        #expect(DomainRouteQuery.parse("  MUSE.AI.  ") == DomainRouteQuery(host: "muse.ai", port: 443))
        #expect(
            DomainRouteQuery.parse("https://ChatGPT.com/c/123?foo=bar")
                == DomainRouteQuery(host: "chatgpt.com", port: 443))
        #expect(DomainRouteQuery.parse("http://example.com/test") == DomainRouteQuery(host: "example.com", port: 80))
        #expect(DomainRouteQuery.parse("api.openai.com:8443") == DomainRouteQuery(host: "api.openai.com", port: 8443))
        #expect(DomainRouteQuery.parse("1.1.1.1") == DomainRouteQuery(host: "1.1.1.1", port: 443))

        #expect(DomainRouteQuery.parse("") == nil)
        #expect(DomainRouteQuery.parse("localhost") == nil)
        #expect(DomainRouteQuery.parse("not a domain") == nil)
        #expect(DomainRouteQuery.parse("ftp://example.com") == nil)
        #expect(DomainRouteQuery.parse("example.com:99999") == nil)
    }

    @Test
    func logParserHandlesNormalRuleSetMatchRejectAndBracketedNodeNames() {
        let known: Set<String> = ["AI", "US-手动", "pq-[0.5x] US-01", "PROXY"]

        let ruleSetLine =
            "[TCP] 127.0.0.1:61765 --> muse.ai:443 match RuleSet(AI_All_Domain) using AI[pq-[0.5x] US-01]"
        let parsedRuleSet = DomainRouteLogMatch.parse(
            payload: ruleSetLine,
            expectedHost: "muse.ai",
            expectedPort: 443,
            expectedSourcePort: 61765,
            requireSourcePort: true,
            knownProxies: known)
        #expect(parsedRuleSet == DomainRouteLogMatch(
            ruleType: "RuleSet",
            rulePayload: "AI_All_Domain",
            policy: "AI",
            leafProxy: "pq-[0.5x] US-01",
            dialError: nil))

        // Different source port must be ignored on loopback.
        #expect(DomainRouteLogMatch.parse(
            payload: ruleSetLine,
            expectedHost: "muse.ai",
            expectedPort: 443,
            expectedSourcePort: 50000,
            requireSourcePort: true,
            knownProxies: known) == nil)

        // Different source port is tolerated when probing a remote NATed host.
        #expect(DomainRouteLogMatch.parse(
            payload: ruleSetLine,
            expectedHost: "muse.ai",
            expectedPort: 443,
            expectedSourcePort: 50000,
            requireSourcePort: false,
            knownProxies: known)?.policy == "AI")

        let matchLine = "[TCP] 127.0.0.1:61777 --> fallback.invalid:443 match Match using PROXY[DIRECT]"
        let parsedMatch = DomainRouteLogMatch.parse(
            payload: matchLine,
            expectedHost: "fallback.invalid",
            expectedPort: 443,
            expectedSourcePort: 61777,
            requireSourcePort: true,
            knownProxies: known)
        #expect(parsedMatch == DomainRouteLogMatch(
            ruleType: "Match",
            rulePayload: nil,
            policy: "PROXY",
            leafProxy: "DIRECT",
            dialError: nil))

        let rejectLine = "[TCP] 127.0.0.1:61616 --> blocked.example:443 match Domain(blocked.example) using REJECT"
        let parsedReject = DomainRouteLogMatch.parse(
            payload: rejectLine,
            expectedHost: "blocked.example",
            expectedPort: 443,
            expectedSourcePort: 61616,
            requireSourcePort: true,
            knownProxies: known)
        #expect(parsedReject == DomainRouteLogMatch(
            ruleType: "Domain",
            rulePayload: "blocked.example",
            policy: "REJECT",
            leafProxy: nil,
            dialError: nil))
    }

    @Test
    func logParserHandlesDialFailureAndGlobalDirectModes() {
        let dialLine =
            "[TCP] dial AI (match DomainSuffix/muse.ai) 127.0.0.1:61615 --> muse.ai:443 error: dial tcp: connection refused"
        let parsedDial = DomainRouteLogMatch.parse(
            payload: dialLine,
            expectedHost: "muse.ai",
            expectedPort: 443,
            expectedSourcePort: 61615,
            requireSourcePort: true)
        #expect(parsedDial == DomainRouteLogMatch(
            ruleType: "DomainSuffix",
            rulePayload: "muse.ai",
            policy: "AI",
            leafProxy: nil,
            dialError: "dial tcp: connection refused"))

        // Process annotations appended under find-process-mode: strict/always
        let processAnnotatedDial =
            "[TCP] dial AI (match RuleSet/AI_All_Domain) 127.0.0.1:59812(MihoLens) --> muse.ai:443 error: context deadline exceeded"
        let parsedProcessDial = DomainRouteLogMatch.parse(
            payload: processAnnotatedDial,
            expectedHost: "muse.ai",
            expectedPort: 443,
            expectedSourcePort: 59812,
            requireSourcePort: true)
        #expect(parsedProcessDial == DomainRouteLogMatch(
            ruleType: "RuleSet",
            rulePayload: "AI_All_Domain",
            policy: "AI",
            leafProxy: nil,
            dialError: "context deadline exceeded"))

        let processAnnotatedNormal =
            "[TCP] [::1]:59813(MihoLens Beta) --> chatgpt.com:443 match RuleSet(AI_All_Domain) using AI[pq-US-01]"
        let parsedProcessNormal = DomainRouteLogMatch.parse(
            payload: processAnnotatedNormal,
            expectedHost: "chatgpt.com",
            expectedPort: 443,
            expectedSourcePort: 59813,
            requireSourcePort: true)
        #expect(parsedProcessNormal == DomainRouteLogMatch(
            ruleType: "RuleSet",
            rulePayload: "AI_All_Domain",
            policy: "AI",
            leafProxy: "pq-US-01",
            dialError: nil))

        let globalLine = "[TCP] 127.0.0.1:62605 --> muse.ai:443 using GLOBAL[US-01]"
        let parsedGlobal = DomainRouteLogMatch.parse(
            payload: globalLine,
            expectedHost: "muse.ai",
            expectedPort: 443,
            expectedSourcePort: 62605,
            requireSourcePort: true)
        #expect(parsedGlobal == DomainRouteLogMatch(
            ruleType: nil,
            rulePayload: nil,
            policy: "GLOBAL",
            leafProxy: "US-01",
            dialError: nil))

        let directLine = "[TCP] 127.0.0.1:62614 --> muse.ai:443 using DIRECT"
        let parsedDirect = DomainRouteLogMatch.parse(
            payload: directLine,
            expectedHost: "muse.ai",
            expectedPort: 443,
            expectedSourcePort: 62614,
            requireSourcePort: true)
        #expect(parsedDirect == DomainRouteLogMatch(
            ruleType: nil,
            rulePayload: nil,
            policy: "DIRECT",
            leafProxy: nil,
            dialError: nil))
    }

    @Test
    func chainResolutionExpandsNestedSelectorsAndGuardsCycles() {
        let proxies: [String: ProxyGroup] = [
            "AI": ProxyGroup(name: "AI", type: "Selector", now: "US-手动", all: ["US-手动", "JP-手动"]),
            "US-手动": ProxyGroup(name: "US-手动", type: "Selector", now: "pq-US-01", all: ["pq-US-01", "cx-US-02"]),
            "pq-US-01": ProxyGroup(name: "pq-US-01", type: "VLESS", now: nil, all: []),
            "CycleA": ProxyGroup(name: "CycleA", type: "Selector", now: "CycleB", all: ["CycleB"]),
            "CycleB": ProxyGroup(name: "CycleB", type: "Selector", now: "CycleA", all: ["CycleA"]),
        ]

        let resolved = DomainRouteProbe.resolveChain(policy: "AI", leafProxy: "pq-US-01", proxies: proxies)
        #expect(resolved.chain == ["AI", "US-手动", "pq-US-01"])
        #expect(resolved.finalNode == "pq-US-01")
        #expect(resolved.finalNodeType == "VLESS")

        let cyclic = DomainRouteProbe.resolveChain(policy: "CycleA", leafProxy: nil, proxies: proxies)
        #expect(cyclic.chain == ["CycleA", "CycleB"])
    }

    @Test
    func ruleMatcherFindsCandidatesByRuleTypeAndPayload() {
        let rules = [
            RuleItem(type: "RuleSet", payload: "AI_All_Domain", proxy: "AI", index: 0),
            RuleItem(type: "DomainSuffix", payload: "muse.ai", proxy: "AI", index: 1),
            RuleItem(type: "Match", payload: "", proxy: "PROXY", index: 2),
        ]

        #expect(ConnectionRuleMatcher.candidates(ruleType: "RuleSet", payload: "AI_All_Domain", in: rules).count == 1)
        #expect(ConnectionRuleMatcher.candidates(ruleType: "DomainSuffix", payload: "MUSE.AI", in: rules).count == 1)
        #expect(ConnectionRuleMatcher.candidates(ruleType: "Match", payload: nil, in: rules).count == 1)
        #expect(ConnectionRuleMatcher.candidates(ruleType: nil, payload: nil, in: rules).isEmpty)
    }
}

@MainActor
struct DomainRouteIntegrationTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"] != nil))
    func realCoreProbesRuleSetRejectMatchDialFailureAndModesUnderSilentLogLevel() async throws {
        let binary = try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"])
        var ports = Set<UInt16>()
        while ports.count < 2 { ports.insert(try self.availablePort()) }
        let ordered = ports.sorted()
        let apiPort = ordered[0], proxyPort = ordered[1]

        let fixture = try QuickRuleFixture(yaml: """
            mixed-port: \(proxyPort)
            external-controller: 127.0.0.1:\(apiPort)
            secret: "test-secret"
            mode: rule
            log-level: silent
            find-process-mode: strict
            tun: {enable: false}
            proxies:
              - {name: DummyNode, type: http, server: 127.0.0.1, port: 1}
            proxy-groups:
              - {name: US-手动, type: select, proxies: [DummyNode]}
              - {name: AI, type: select, proxies: [US-手动]}
              - {name: PROXY, type: select, proxies: [DIRECT]}
            rule-providers:
              AI_Custom:
                type: inline
                behavior: domain
                payload:
                  - "+.muse.ai"
            rules:
              - RULE-SET,AI_Custom,AI
              - DOMAIN,blocked.example,REJECT
              - MATCH,PROXY
            """)
        defer { fixture.clean() }

        let core = Process()
        core.executableURL = URL(fileURLWithPath: binary)
        core.arguments = ["-d", fixture.root.path, "-f", fixture.config.path]
        core.standardOutput = FileHandle.nullDevice
        core.standardError = FileHandle.nullDevice
        try core.run()
        defer { if core.isRunning { core.terminate(); core.waitUntilExit() } }

        let client = MihomoAPIService(controller: "127.0.0.1:\(apiPort)", secret: "test-secret")
        var ready = false
        for _ in 0..<100 {
            if let _: VersionInfo = try? await client.request(.version) { ready = true; break }
            try await Task.sleep(for: .milliseconds(30))
        }
        try #require(ready)

        // 1. RULE-SET matching a nested manual group whose leaf node refuses connection (dial error path)
        let museOutcome = await DomainRouteProbe.probe(
            rawInput: "https://muse.ai/chat",
            client: client,
            proxyHost: "127.0.0.1")
        guard case let .matched(muse) = museOutcome else {
            Issue.record("Expected matched outcome for muse.ai, got \(museOutcome)")
            return
        }
        #expect(muse.mode == .rule)
        #expect(muse.canonicalRuleType == "RULE-SET")
        #expect(muse.rulePayload == "AI_Custom")
        #expect(muse.policy == "AI")
        #expect(muse.chain == ["AI", "US-手动", "DummyNode"])
        #expect(muse.finalNode == "DummyNode")
        #expect(muse.dialError != nil)

        // 2. REJECT rule
        let rejectOutcome = await DomainRouteProbe.probe(
            rawInput: "blocked.example",
            client: client,
            proxyHost: "127.0.0.1")
        guard case let .matched(rejected) = rejectOutcome else {
            Issue.record("Expected matched outcome for blocked.example, got \(rejectOutcome)")
            return
        }
        #expect(rejected.canonicalRuleType == "DOMAIN")
        #expect(rejected.rulePayload == "blocked.example")
        #expect(rejected.finalNode == "REJECT")

        // 3. Direct mode bypass
        try await client.requestNoResponse(.patchConfigs(body: ["mode": .string("direct")]))
        let directOutcome = await DomainRouteProbe.probe(
            rawInput: "muse.ai",
            client: client,
            proxyHost: "127.0.0.1")
        guard case let .matched(directResult) = directOutcome else {
            Issue.record("Expected matched outcome in direct mode, got \(directOutcome)")
            return
        }
        #expect(directResult.mode == .direct)
        #expect(directResult.ruleType == nil)
        #expect(directResult.finalNode == "DIRECT")
    }

    private func availablePort() throws -> UInt16 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw CocoaError(.fileReadUnknown) }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, size) }
        }
        guard result == 0 else { throw CocoaError(.fileReadUnknown) }
        var length = size
        let read = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        guard read == 0 else { throw CocoaError(.fileReadUnknown) }
        return UInt16(bigEndian: address.sin_port)
    }
}
