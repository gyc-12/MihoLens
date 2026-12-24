import Foundation
import Testing
@testable import MihoLens

@MainActor
struct ProxyRefreshBenchmarks {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_PROXY_BENCHMARK"] == "1"))
    func proxyRefreshBenchmark() throws {
        for count in [100, 800, 2400] {
            let names = (0..<count).map { "東京 JP-HK-Node-\($0)" }
            var groups = [String: ProxyGroup]()
            let groupNames = (0..<16).map { "Policy-\($0)" }
            for group in groupNames {
                groups[group] = ProxyGroup(name: group, type: "Selector", now: names[0], all: names)
            }
            groups["GLOBAL"] = ProxyGroup(name: "GLOBAL", type: "Selector", now: groupNames[0], all: groupNames)
            let history = [38, 42, 47, 45]
            let raw = history.enumerated().map { ["delay": String($0.element), "time": "2026-01-01T00:0\($0.offset):00Z"] }
            let values: [[String: Any]] = names.map { ["name": $0, "type": "Shadowsocks", "history": raw] }
            let nodes = try JSONDecoder().decode([ProviderProxyNode].self, from: JSONSerialization.data(withJSONObject: values))
            #expect(nodes[0].latencyHistory.compactMap(\.time).count == 4)
            let fixture = ProviderDetail(name: "example", vehicleType: "HTTP", testUrl: nil, timeout: nil, updatedAt: nil, ruleCount: nil, subscriptionInfo: nil, proxies: nodes)
            for mode in ["provider-cache", "inline"] {
                let env = try NativeRuleTestEnvironment(systemProxy: SimulatedProxy())
                let model = env.model
                model.controller = "127.0.0.1:1"
                defer { model.cancelOwnedTasks(); env.clean() }
                var input = groups
                if mode == "inline" {
                    for name in names { input[name] = ProxyGroup(name: name, type: "Shadowsocks", all: [], latencyHistory: nodes[0].latencyHistory) }
                } else {
                    model.proxyProvidersDetail = ["example": fixture]
                }
                let snapshot = ProxyGroupsResponse(proxies: input)
                var times = [Double]()
                let clock = ContinuousClock()
                for iteration in 0..<55 {
                    let span = clock.measure {
                        model.applyProxyGroupsResponse(snapshot, proxyProviders: nil)
                    }
                    if iteration >= 5 {
                        let parts = span.components
                        times.append(Double(parts.seconds) * 1e3 + Double(parts.attoseconds) / 1e15)
                    }
                }
                times.sort()
                #expect(model.proxyGroups.count == 17)
                #expect(model.proxyLatencyHistory.count == count)
                print("DATED \(mode) nodes=\(count) p50=\(times[24]) ms p95=\(times[47]) ms")
            }
        }
    }
}
