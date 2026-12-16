import Foundation
import Testing

@testable import MihoLens

@MainActor
struct SearchPipelineBenchmarkTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_SEARCH_BENCHMARK"] == "1"))
    func searchPipelineBenchmarks() async {
        for count in [800, 2_400] {
            let names = (0..<count).map { index in
                ["東京 JP", "香港 HK", "新加坡 SG", "美国 US"][index % 4] + " café-\(index)"
            }
            let protocols = ["ss", "hysteria2", "trojan", "selector"]
            let types = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($0.element, protocols[$0.offset % protocols.count]) })
            let folded = Set(names.enumerated().filter { $0.offset % 13 == 0 }.map(\.element))
            let keywords = ["j", "jp", "hk", "cafe-1", "ss", "group", "新加坡", "no-match", ""]
            Self.report("nodes-\(count)", samples: 45) { i in
                let filter = ProxyNodeFilter(query: keywords[i % keywords.count])
                let output = filter.evaluate(names, folded: folded, timedOut: folded, typeForNode: { types[$0] }, delayForNode: { _ in 99 })
                return output.sections.visible.count + output.sections.folded.count
            }
        }
        for count in [2_000, 10_000] {
            let ruleTypes = ["DomainSuffix", "Domain", "IP-CIDR6", "RuleSet", "GeoSite", "Match"]
            let policies = ["香港", "日本", "直连", "DIRECT", "Office", "Reject"]
            let rules = (0..<count).map { index in
                RuleItem(type: ruleTypes[index % ruleTypes.count], payload: "café-\(index).example.test",
                         proxy: policies[index % policies.count], index: index)
            }
            let keywords = ["c", "ca", "cafe-1", "Office", "日本", "ip", "no-match", ""]
            let model = RulesViewModel()
            model.groupByPolicy = true
            Self.report("rules-\(count)", samples: 40) { i in
                model.filterText = keywords[i % keywords.count]
                model.updateVisibleRules(items: rules, providers: [:], source: "fixture.yaml", customLabel: "自定义")
                return model.output.rules.count
            }
            if count == 10_000 {
                await Self.reportScheduled("rules-10000", samples: 40, begin: { i in
                    model.filterText = keywords[i % keywords.count]
                    return model.scheduleVisibleRules(items: rules, providers: [:], source: "fixture.yaml", customLabel: "自定义")
                }, matchCount: { model.output.rules.count })
            }
        }
        let logs = (0..<5_000).map { index in
            AppErrorLogEntry(timestamp: Date(timeIntervalSince1970: 1_750_000_000 + Double(index)),
                             source: index.isMultiple(of: 4) ? .miholens : .mihomo,
                             level: index.isMultiple(of: 7) ? "warning" : "info",
                             message: "[TCP] 127.0.0.1:443 --> café-\(index).example.test match DomainSuffix using 东京 JP")
        }
        let logModel = LogsViewModel()
        let logKeywords = ["c", "caf", "cafe-1", "JP", "东京", "TCP", "no-match", ""]
        Self.report("logs-5000", samples: 40) { i in
            logModel.searchText = logKeywords[i % logKeywords.count]
            logModel.updateVisibleLogs(from: logs, language: .zhHans)
            return logModel.matchingLogs.count
        }
        await Self.reportScheduled("logs-5000", samples: 40, begin: { i in
            logModel.searchText = logKeywords[i % logKeywords.count]
            return logModel.scheduleVisibleLogs(from: logs, language: .zhHans)
        }, matchCount: { logModel.matchingLogs.count })
    }

    private static func report(_ name: String, samples: Int, operation: (Int) -> Int) {
        let clock = ContinuousClock()
        var checksum = 0
        _ = operation(0)
        var milliseconds: [Double] = []
        for i in 1...samples {
            let start = clock.now
            checksum += operation(i)
            let duration = (clock.now - start).components
            milliseconds.append(Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15)
        }
        let sorted = milliseconds.sorted()
        let median = sorted[sorted.count / 2]
        let p95 = sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1]
        print("[search-benchmark] \(name) n=\(samples) p50_ms=\(String(format: "%.3f", median)) p95_ms=\(String(format: "%.3f", p95)) matches=\(checksum)")
    }

    private static func reportScheduled(_ name: String, samples: Int, begin: (Int) -> Task<Void, Never>?,
                                        matchCount: () -> Int) async {
        let clock = ContinuousClock()
        var submitted: [Double] = []
        var completed: [Double] = []
        var checksum = 0
        await begin(0)?.value
        for i in 1...samples {
            let start = clock.now
            let task = begin(i)
            submitted.append(milliseconds(clock.now - start))
            await task?.value
            completed.append(milliseconds(clock.now - start))
            checksum += matchCount()
        }
        let index = Int(ceil(Double(samples) * 0.95)) - 1
        let submitP95 = String(format: "%.3f", submitted.sorted()[index])
        let completeP95 = String(format: "%.3f", completed.sorted()[index])
        print("[search-benchmark] \(name)-ui n=\(samples) submit_p95_ms=\(submitP95) complete_p95_ms=\(completeP95) matches=\(checksum)")
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
    }
}
