import AppKit
import Darwin
import Foundation
import SwiftUI
import Testing

@testable import MihoLens

@MainActor
struct RemainingPerformanceBenchmarks {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_REMAINING_BENCHMARK"] == "1"))
    func panelHostReopenBenchmark() throws {
        _ = NSApplication.shared
        let environment = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore(), systemProxy: SimulatedProxy())
        let model = environment.model
        defer { model.cancelOwnedTasks(); environment.clean() }
        model.activeMenuTab = .proxy
        model.isLatestAppReleaseCheckInFlight = true
        model.trafficStatisticsEnabled = false
        model.statusBarDisplayMode = .iconOnly
        model.controller = "127.0.0.1:1"
        model.proxyGroups = (0..<32).map { index in
            ProxyGroup(name: "Fixture-\(index)", type: "Selector", now: "DIRECT", all: ["DIRECT", "REJECT"])
        }

        let size = CGSize(width: MenuBarLayoutTokens.panelWidth, height: 560)
        let frame = NSRect(origin: .zero, size: size)
        let layout = PopoverLayoutModel(maxPanelHeight: size.height, preferredPanelHeight: size.height)
        let content = MenuBarRootView()
            .environmentObject(model).environmentObject(model.proxyStore).environmentObject(model.trafficStore)
            .environmentObject(model.connectionsStore).environmentObject(model.logsStore).environmentObject(model.remoteMachineStore)
            .environmentObject(layout).environment(\.proxyGroupIconCache, model.proxyGroupIconCache)
            .defaultAppStorage(model.defaults)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.contentViewController = nil; panel.close() }
        let clock = ContinuousClock()
        var fresh: [Double] = []
        var reused: [Double] = []
        func cacheFor<Root: View>(_ content: Root) -> DetachedPanelHost<Root, String> {
            DetachedPanelHost(retention: .seconds(8))
        }
        let cache = cacheFor(content)
        defer { cache.discard() }
        var retainedViewCount = 0
        var reuseHits = 0

        // Never order the probe panel front or touch the live status item.
        for i in 0..<31 {
            autoreleasepool {
                let start = clock.now
                let host = NSHostingController(rootView: content)
                host.sizingOptions = [.standardBounds]
                panel.contentViewController = host
                host.view.frame = frame
                host.view.layoutSubtreeIfNeeded()
                if i > 0 { fresh.append(Self.ms(clock.now - start)) }
                panel.contentViewController = nil
            }
            autoreleasepool {
                let start = clock.now
                let cached = cache.take(scope: "fixture")
                let retained = cached ?? NSHostingController(rootView: content)
                if cached != nil { reuseHits += 1 }
                else { retained.sizingOptions = [.standardBounds] }
                panel.contentViewController = retained
                retained.view.frame = frame
                retained.view.layoutSubtreeIfNeeded()
                if i > 0 { reused.append(Self.ms(clock.now - start)) }
                panel.contentViewController = nil
                if i == 0 { retainedViewCount = Self.viewCount(retained.view) }
                cache.keepDetached(retained, scope: "fixture")
            }
        }
        #expect(!panel.isVisible && panel.contentViewController == nil)
        #expect(retainedViewCount > 1 && reuseHits == 30)
        let heldFootprint = Self.physicalFootprintKiB()
        cache.discard()
        let discardedFootprint = Self.physicalFootprintKiB()
        print("[remaining-bench] panel-fresh n=30 p50=\(Self.percentile(fresh, 0.5))ms p95=\(Self.percentile(fresh, 0.95))ms")
        print("[remaining-bench] panel-retained n=30 p50=\(Self.percentile(reused, 0.5))ms p95=\(Self.percentile(reused, 0.95))ms detached_views=\(retainedViewCount)")
        if let heldFootprint, let discardedFootprint {
            print("[remaining-bench] panel process_footprint_held_kib=\(heldFootprint) immediately_after_discard_kib=\(discardedFootprint)")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_REMAINING_BENCHMARK"] == "1"))
    func trafficFrameBenchmark() async throws {
        let now = Date(timeIntervalSince1970: 1_794_780_000)
        for size in [128, 1_200] {
            let frameCount = 36
            let frames = try (0..<frameCount).map { sample in
                var connections: [[String: Any]] = (0..<size).map { index in
                    [
                        "id": "active-\(index)",
                        "start": "2026-12-16T01:02:03.000Z",
                        "upload": (sample + 1) * 10,
                        "download": (sample + 1) * 65,
                        "chains": [index.isMultiple(of: 3) ? "DIRECT" : "Node", "Fixture"],
                        "metadata": ["host": " API-\(index % 32).Example.Test ",
                                     "process": index.isMultiple(of: 4) ? "" : " Browser ",
                                     "processPath": " /Applications/Browser.app/Contents/MacOS/Browser "],
                    ]
                }
                connections.append([
                    "id": "short-\(sample)", "upload": 7, "download": 11,
                    "chains": ["DIRECT"], "metadata": ["host": "short.example.test", "process": "Short"],
                ])
                return try JSONSerialization.data(withJSONObject: ["connections": connections])
            }
            let clock = ContinuousClock()
            for acknowledged in [false, true] {
                var times: [Double] = []
                for sample in 0..<7 {
                    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("miholens-traffic-bench-\(UUID())")
                    defer { try? FileManager.default.removeItem(at: scratch) }
                    let collector = TrafficStatisticsCollector(databaseURL: scratch.appendingPathComponent("traffic.sqlite"))
                    let start = clock.now
                    for (index, frame) in frames.enumerated() {
                        let capturedAt = now.addingTimeInterval(Double(index) * 2.5)
                        if acknowledged { await collector.recordAndWait(frame, targetID: "fixture", now: capturedAt) }
                        else { collector.enqueue(frame, targetID: "fixture", now: capturedAt) }
                    }
                    let report = try await collector.queryReport(targetID: "fixture", range: .day, filter: .all, now: now + 100)
                    if sample > 0 { times.append(Self.ms(clock.now - start) / Double(frameCount)) }
                    #expect(report.totalUpload == Int64(frameCount * (size * 10 + 7)))
                    #expect(report.totalDownload == Int64(frameCount * (size * 65 + 11)))
                    #expect(report.topApps.first { $0.appName == "Short" }?.connHits == Int64(frameCount))
                }
                let mode = acknowledged ? "-ack" : ""
                print("[remaining-bench] traffic-\(size)\(mode) six_runs mean_per_frame_p50=\(Self.percentile(times, 0.5))ms max=\(Self.percentile(times, 1))ms frames_per_run=\(frameCount) short_samples=\(frameCount)")
            }
        }
    }

    private static func physicalFootprintKiB() -> UInt64? {
        var info = task_vm_info_data_t()
        let size = MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride
        var count = mach_msg_type_number_t(size)
        let status = withUnsafeMutablePointer(to: &info) { info in
            info.withMemoryRebound(to: integer_t.self, capacity: size) { pointer in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), pointer, &count)
            }
        }
        return status == KERN_SUCCESS ? info.phys_footprint / 1_024 : nil
    }

    private static func viewCount(_ view: NSView) -> Int {
        1 + view.subviews.reduce(0) { $0 + Self.viewCount($1) }
    }

    private static func ms(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
    }

    private static func percentile(_ values: [Double], _ percentile: Double) -> String {
        let index = max(0, Int(ceil(Double(values.count) * percentile)) - 1)
        return String(format: "%.3f", values.sorted()[index])
    }
}
