import AppKit
import Foundation
import SwiftUI
import Testing

@testable import MihoLens

@MainActor
struct RemainingPerformanceTests {
    private final class ReadProbe {
        var reads = 0
        var handled = 0
        var releaseFirst: CheckedContinuation<Void, Never>?
    }

    private enum EndOfFrames: Error {
        case finished
    }

    @Test func waitingForStatisticsSerializesSocketReadsAndKeepsShortConnections() async throws {
        let now = Date()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("miholens-backpressure-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let collector = TrafficStatisticsCollector(databaseURL: directory.appendingPathComponent("counts.sqlite"))
        let frames = [
            #"{"connections":[{"id":"persistent","upload":10,"download":20,"metadata":{"process":"A"}},{"id":"short1","upload":3,"download":4,"metadata":{"process":"Short"}}]}"#,
            #"{"connections":[{"id":"persistent","upload":15,"download":25,"metadata":{"process":"A"}},{"id":"short2","upload":7,"download":8,"metadata":{"process":"Short"}}]}"#,
            #"{"connections":[{"id":"persistent","upload":25,"download":35,"metadata":{"process":"A"}}]}"#,
        ]
        let probe = ReadProbe()
        let playback = Task {
            do {
                try await StreamCoordinator.consumeMessages(receive: {
                    guard probe.reads < frames.count else { throw EndOfFrames.finished }
                    defer { probe.reads += 1 }
                    return .string(frames[probe.reads])
                }, normalize: StreamCoordinator.normalizeWebSocketPayload) { payload in
                    if probe.handled == 0 {
                        await withCheckedContinuation { probe.releaseFirst = $0 }
                    }
                    await collector.recordAndWait(payload, targetID: "fixture", now: now + Double(probe.handled) * 2.5)
                    probe.handled += 1
                }
            } catch EndOfFrames.finished {
                // A scripted socket EOF.
            } catch {
                Issue.record("Unexpected scripted receive error: \(error)")
            }
        }
        defer {
            playback.cancel()
            probe.releaseFirst?.resume()
            probe.releaseFirst = nil
        }

        let deadline = ContinuousClock.now + .seconds(1)
        while probe.releaseFirst == nil, ContinuousClock.now < deadline { await Task.yield() }
        let release = try #require(probe.releaseFirst)
        probe.releaseFirst = nil
        #expect(probe.reads == 1 && probe.handled == 0)
        release.resume()
        await playback.value
        #expect(probe.reads == 3 && probe.handled == 3)
        let report = try await collector.queryReport(targetID: "fixture", range: .day, filter: .all, now: now + 10)
        #expect(report.totalUpload == 35 && report.totalDownload == 47)
        #expect(report.topApps.first { $0.appName == "Short" }?.connHits == 2)
    }

    @Test func trafficAttributionChangesOnTheNextAcceptedFrame() async throws {
        let now = Date()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("miholens-attribution-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let collector = TrafficStatisticsCollector(databaseURL: directory.appendingPathComponent("counts.sqlite"))
        let frames = [
            #"{"connections":[{"id":"one","upload":10,"download":20,"chains":["direct"],"metadata":{"host":" Old.Example.Test ","processPath":"/fixture/Old App"}}]}"#,
            #"{"connections":[{"id":"one","upload":13,"download":25,"chains":["Node","DIRECT"],"metadata":{"sniffHost":" NEW.Example.Test ","process":" New App "}}]}"#,
            #"{"connections":[{"id":"one","upload":113,"download":125,"chains":["REJECT-DROP"],"metadata":{"host":"rejected.example.test","process":"Rejected"}}]}"#,
            #"{"connections":[{"id":"one","upload":115,"download":129,"chains":["PASS"],"metadata":{"host":" Last.Example.Test ","process":" Last App "}}]}"#,
        ]
        for (offset, frame) in frames.enumerated() {
            await collector.recordAndWait(Data(frame.utf8), targetID: "fixture", now: now + Double(offset) * 2.5)
        }
        let report = try await collector.queryReport(targetID: "fixture", range: .day, filter: .all, now: now + 10)
        #expect(report.totalUpload == 15 && report.totalDownload == 29)
        #expect(report.directTotal == 36 && report.proxyTotal == 8)
        #expect(report.topDomains.map(\.domain) == ["old.example.test", "new.example.test", "last.example.test"])
        #expect(report.topApps.first { $0.appName == "Old App" }?.appPath == "/fixture/Old App")
        #expect(report.topApps.first { $0.appName == "New App" }?.connHits == 0)
    }

    private final class WeakHostProbe {
        weak var value: NSViewController?
    }

    @Test func detachedHostOnlyReusesTheCorrectScopeAndReleasesAfterExpiry() async throws {
        _ = NSApplication.shared
        let cache = DetachedPanelHost<Text, String>(retention: .milliseconds(60))
        var host: NSHostingController<Text>? = NSHostingController(rootView: Text("Fixture"))
        let released = WeakHostProbe()
        released.value = host
        cache.keepDetached(try #require(host), scope: "remote-one")
        #expect(cache.take(scope: "remote-one") === host)

        cache.keepDetached(try #require(host), scope: "remote-one")
        #expect(cache.take(scope: "remote-two") == nil)
        cache.keepDetached(try #require(host), scope: "remote-one")
        host = nil
        #expect(released.value != nil)
        let deadline = ContinuousClock.now + .seconds(5)
        while released.value != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(released.value == nil)
        #expect(cache.take(scope: "remote-one") == nil)
    }

    @Test func detachedHostKeepsItsScrollOffsetButNeverKeepsThePanelMounted() async throws {
        _ = NSApplication.shared
        let offset = PanelScrollOffset()
        let root = ScrollView {
            VStack {
                ForEach(0..<80) { i in
                    Text("fixture row \(i)").frame(height: 40)
                }
            }.background { PanelScrollCheckpoint(position: offset) }
        }
        let host = NSHostingController(rootView: root)
        func cacheFor<Root: View>(_ host: NSHostingController<Root>) -> DetachedPanelHost<Root, String> {
            DetachedPanelHost(retention: .seconds(3))
        }
        let cache = cacheFor(host)
        let frame = NSRect(x: 0, y: 0, width: 390, height: 360)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { cache.discard(); panel.contentViewController = nil; panel.close() }
        func findScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews {
                if let scroll = findScroll(child) { return scroll }
            }
            return nil
        }

        panel.contentViewController = host
        host.view.frame = frame
        host.view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(60))
        let first = try #require(findScroll(host.view))
        first.contentView.scroll(to: NSPoint(x: 0, y: 240))
        first.reflectScrolledClipView(first.contentView)
        try await Task.sleep(for: .milliseconds(30))
        #expect(abs(offset.y - 240) < 2)

        panel.contentViewController = nil
        cache.keepDetached(host, scope: "fixture")
        #expect(host.view.window == nil && panel.contentViewController == nil && !panel.isVisible)
        let resumed = try #require(cache.take(scope: "fixture"))
        #expect(resumed === host)
        panel.contentViewController = resumed
        resumed.view.frame = frame
        resumed.view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(60))
        let current = try #require(findScroll(resumed.view))
        #expect(abs(current.documentVisibleRect.minY - 240) < 2)
    }
}
