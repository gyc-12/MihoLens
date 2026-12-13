import AppKit
import Combine
import CryptoKit
import Testing

@testable import MihoLens

@MainActor
struct MemoryFootprintTests {
    private let applicationPath = "/System/Applications/TextEdit.app"

    @Test func brandImagesAndDockIconUseSingleBitmaps() throws {
        for variant in AppIconVariant.allCases {
            let image = try #require(BrandIcon.image(for: variant))
            try self.expectBitmap(image, pixels: 96, points: 48)
            #expect(BrandIcon.image(for: variant) === image)
        }
        #expect(BrandIcon.image === BrandIcon.image(for: .obsidian))

        let app = NSApplication.shared
        let previousVariant = BrandIcon.activeVariant
        defer { BrandIcon.applyApplicationIcon(previousVariant, syncBundleIcon: false) }
        let dockIcon = try #require(BrandIcon.applicationIcon(for: .sage))
        try self.expectBitmap(dockIcon, pixels: 256, points: 128)
        BrandIcon.applyApplicationIcon(.sage, syncBundleIcon: false)
        // AppKit can return its own snapshot representation from this getter.
        let snapshot = try #require(app.applicationIconImage)
        let width = try #require(snapshot.representations.first?.pixelsWide)
        #expect(width == 128 || width == 256)
        try self.expectBitmap(snapshot, pixels: width, points: 128, requireBitmapRepresentation: false)
        #expect(BrandIcon.activeImage === BrandIcon.image(for: .sage))
    }

    @Test func fileIconThumbnailsReusePathAndSizeUntilCleared() throws {
        FileIconThumbnailCache.clear()
        defer { FileIconThumbnailCache.clear() }
        let icon = try #require(FileIconThumbnailCache.icon(forFile: self.applicationPath))
        try self.expectBitmap(icon, pixels: 48, points: 24)
        #expect(FileIconThumbnailCache.icon(forFile: self.applicationPath) === icon)

        let smaller = try #require(FileIconThumbnailCache.icon(forFile: self.applicationPath, pixelSize: 32))
        try self.expectBitmap(smaller, pixels: 32, points: 16)
        #expect(FileIconThumbnailCache.icon(forFile: self.applicationPath, pixelSize: 32) === smaller)

        FileIconThumbnailCache.clear()
        let reloaded = try #require(FileIconThumbnailCache.icon(forFile: self.applicationPath))
        #expect(reloaded !== icon)
        try self.expectBitmap(reloaded, pixels: 48, points: 24)
    }

    @Test func connectionsTextWidthCacheCanBeClearedAndRebuilt() {
        let view = ConnectionsTabView()
        let text = UUID().uuidString
        let size: CGFloat = 11
        let weight: NSFont.Weight = .medium
        let key = "\(text)\0\(size)\0\(weight.rawValue)" as NSString
        let cache = ConnectionsTabView.textWidthCache
        #expect(cache.countLimit == 512)

        let width = view.connectionsMonospacedTextWidth(text, size: size, weight: weight)
        #expect(width > 0)
        #expect(cache.object(forKey: key)?.doubleValue == Double(width))
        ConnectionsTabView.clearTextWidthCache()
        #expect(cache.object(forKey: key) == nil)
        #expect(view.connectionsMonospacedTextWidth(text, size: size, weight: weight) == width)
        #expect(cache.object(forKey: key)?.doubleValue == Double(width))
    }

    @Test func releasingTransientCachesRebuildsFromCurrentData() async throws {
        let environment = try NativeRuleTestEnvironment()
        defer { environment.clean() }
        let model = environment.model
        let sourceURL = environment.home.appendingPathComponent("group.png")
        let hash = SHA256.hash(data: Data(sourceURL.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        let iconDirectory = model.workingDirectoryManager.iconDirectoryURL
        try FileManager.default.createDirectory(at: iconDirectory, withIntermediateDirectories: true)
        let cachedFile = iconDirectory.appendingPathComponent(hash)
        let originalIcon = try self.brandPNG(.obsidian)
        let updatedIcon = try self.brandPNG(.sage)
        try #require(originalIcon != updatedIcon)
        try originalIcon.write(to: cachedFile)
        try #require(await model.proxyGroupIconCache.imageData(for: sourceURL) == originalIcon)
        try updatedIcon.write(to: cachedFile, options: .atomic)

        let originalConfig = try Data(contentsOf: environment.config)
        let revision = model.nativeRuleDocumentRevision
        let rules = model.displayedRuleItems.map(\.payload)
        #expect(model.nativeRulesPresentationCache?.items != nil)
        model.nativeHealthcheckCache = NativeHealthcheckCache(documentRevision: revision, settings: [:])
        let fileIcon = try #require(FileIconThumbnailCache.icon(forFile: self.applicationPath))
        let widthKey = UUID().uuidString as NSString
        ConnectionsTabView.textWidthCache.setObject(NSNumber(value: 20), forKey: widthKey)

        let release = model.releaseTransientUICaches()
        #expect(model.nativeRulesPresentationCache == nil)
        #expect(model.nativeHealthcheckCache == nil)
        #expect(ConnectionsTabView.textWidthCache.object(forKey: widthKey) == nil)
        #expect(FileIconThumbnailCache.icon(forFile: self.applicationPath) !== fileIcon)
        #expect(model.nativeRuleDocumentRevision == revision)
        #expect(model.displayedRuleItems.map(\.payload) == rules)
        #expect(try Data(contentsOf: environment.config) == originalConfig)

        await release.value
        #expect(await model.proxyGroupIconCache.imageData(for: sourceURL) == updatedIcon)
    }

    @Test func statusItemDrawsOneBitmapForTheEffectiveScale() throws {
        let content = StatusItemContentView()
        let display = MenuBarDisplay(
            mode: .speedOnly, symbolName: nil, speedLines: .init(up: "1K↑", down: "2K↓"),
            isRunning: true, isTunEnabled: false)
        content.apply(display: display)
        let defaultImage = try #require(content.image)
        #expect(defaultImage.representations.first?.pixelsWide == Int(defaultImage.size.width * 2))

        let scales: [(requested: CGFloat, effective: CGFloat)] = [(0.5, 1), (1.5, 1.5), (2, 2), (4, 3)]
        for (requested, effective) in scales {
            content.apply(display: display, backingScaleFactor: requested)
            let image = try #require(content.image)
            #expect(image.isTemplate)
            #expect(image.representations.count == 1)
            let bitmap = try #require(image.representations.first as? NSBitmapImageRep)
            #expect(bitmap.size == image.size)
            #expect(bitmap.pixelsWide == Int((image.size.width * effective).rounded(.up)))
            #expect(bitmap.pixelsHigh == Int((image.size.height * effective).rounded(.up)))
        }
    }

    @Test func commandsPublishOnlyChangesThatAffectMenus() async throws {
        let environment = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
        defer { environment.clean() }
        let model = environment.model
        let state = AppCommandsState(session: model)
        var updates: [AppCommandsState.Snapshot] = []
        let observation = state.$snapshot.sink { updates.append($0) }
        defer { observation.cancel() }

        model.traffic = TrafficSnapshot(up: 100, down: 200, upTotal: nil, downTotal: nil)
        model.connectionsStore.applySnapshot([ConnectionSummary(id: "live", upload: nil, download: nil, start: nil,
                                                               rule: nil, rulePayload: nil, chains: nil, metadata: nil)])
        model.errorLogs = [AppErrorLogEntry(level: "info", message: "test")]
        model.version = "refreshed"
        model.currentMode = .global
        model.isSystemProxyEnabled = true
        model.apiStatus = .degraded
        await self.drainCommandUpdates()
        #expect(updates.count == 1)

        model.uiLanguage = .en
        model.isTunEnabled = true
        await self.drainCommandUpdates()
        #expect(updates.count == 2)
        #expect(state.snapshot.language == .en)
        #expect(state.snapshot.isTunEnabled)
        #expect(state.snapshot.isTunToggleEnabled)
        #expect(state.snapshot.primaryCoreActionLabel == model.tr("app.primary.restart"))

        model.isTunEnabled = true
        await self.drainCommandUpdates()
        #expect(updates.count == 2)

        model.coreActionState = .starting
        await self.drainCommandUpdates()
        #expect(updates.count == 3)
        #expect(!state.snapshot.isTunToggleEnabled)
        #expect(!state.snapshot.isPrimaryCoreActionEnabled)
        #expect(!state.snapshot.isStopEnabled)
        #expect(state.snapshot.primaryCoreActionLabel == model.tr("app.primary.processing"))

        let machine = RemoteMachine(name: "Remote", host: "127.0.0.1", port: 1)
        model.remoteMachineStore.addMachine(machine)
        model.remoteMachineStore.selectTarget(.remote(machine))
        model.apiStatus = .healthy
        model.coreActionState = .idle
        await self.drainCommandUpdates()
        #expect(updates.count == 4)
        #expect(state.snapshot.isModeSwitchEnabled)
        #expect(state.snapshot.isTunToggleEnabled)
        #expect(!state.snapshot.isPrimaryCoreActionEnabled)
        #expect(!state.snapshot.isStopEnabled)

        model.remoteMachineStore.selectTarget(.local)
        model.apiStatus = .unknown
        await self.drainCommandUpdates()
        #expect(updates.count == 5)
        #expect(!state.snapshot.isModeSwitchEnabled)
        #expect(state.snapshot.isPrimaryCoreActionEnabled)
        #expect(state.snapshot.isStopEnabled)
    }

    private func expectBitmap(_ image: NSImage, pixels: Int, points: CGFloat, requireBitmapRepresentation: Bool = true) throws {
        let size = NSSize(width: points, height: points)
        #expect(image.size == size)
        #expect(image.representations.count == 1)
        let bitmap = try #require(image.representations.first)
        if requireBitmapRepresentation { #expect(bitmap is NSBitmapImageRep) }
        #expect(bitmap.pixelsWide == pixels)
        #expect(bitmap.pixelsHigh == pixels)
        #expect(bitmap.size == size)
    }

    private func brandPNG(_ variant: AppIconVariant) throws -> Data {
        let image = try #require(BrandIcon.image(for: variant))
        let bitmap = try #require(image.representations.first as? NSBitmapImageRep)
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    private func drainCommandUpdates() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}
