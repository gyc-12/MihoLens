import AppKit

enum AppIconVariant: String, CaseIterable, Identifiable, Sendable {
    case obsidian
    case silver
    case sage
    case slate
    case sand
    case terracotta

    var id: Self { self }

    var assetName: String {
        switch self {
        case .obsidian: "BrandLogo"
        case .silver: "AppIconSilver"
        case .sage: "AppIconSage"
        case .slate: "AppIconSlate"
        case .sand: "AppIconSand"
        case .terracotta: "AppIconTerracotta"
        }
    }

    var fallbackFileName: String {
        switch self {
        case .obsidian: "logo.png"
        case .silver: "icon-silver.png"
        case .sage: "icon-sage.png"
        case .slate: "icon-slate.png"
        case .sand: "icon-sand.png"
        case .terracotta: "icon-terracotta.png"
        }
    }

    var titleKey: String {
        switch self {
        case .obsidian: "ui.settings.app_icon.obsidian"
        case .silver: "ui.settings.app_icon.silver"
        case .sage: "ui.settings.app_icon.sage"
        case .slate: "ui.settings.app_icon.slate"
        case .sand: "ui.settings.app_icon.sand"
        case .terracotta: "ui.settings.app_icon.terracotta"
        }
    }
}

@MainActor
enum BrandIcon {
    private static var cachedVariantImages: [AppIconVariant: NSImage] = [:]
    private(set) static var activeVariant: AppIconVariant = .obsidian

    static var image: NSImage? { self.image(for: .obsidian) }
    static var runImage: NSImage? { self.loadIcon(named: "BrandRun", fallbackFileName: "icon-run.png") }
    static var sleepImage: NSImage? { self.loadIcon(named: "BrandSleep", fallbackFileName: "icon-sleep.png") }
    static var tunImage: NSImage? { self.loadIcon(named: "BrandTun", fallbackFileName: "icon-tun.png") }

    static var activeImage: NSImage? {
        self.image(for: self.activeVariant) ?? self.image
    }

    static func image(for variant: AppIconVariant) -> NSImage? {
        if let cached = self.cachedVariantImages[variant] {
            return cached
        }
        let thumbnail = autoreleasepool {
            self.loadIcon(for: variant).flatMap { self.downsample($0, pixelSize: 96, pointSize: 48) }
        }
        self.cachedVariantImages[variant] = thumbnail
        return thumbnail
    }

    static func applicationIcon(for variant: AppIconVariant) -> NSImage? {
        self.loadVariantIconWithFallback(variant).flatMap { self.downsample($0, pixelSize: 256, pointSize: 128) }
    }

    static func applyApplicationIcon(_ variant: AppIconVariant, syncBundleIcon: Bool = true) {
        self.activeVariant = variant
        if let app = NSApp {
            autoreleasepool {
                if let icon = self.applicationIcon(for: variant) {
                    app.applicationIconImage = icon
                }
            }
        }
        guard syncBundleIcon else { return }
        self.syncWritableAppBundleIcon(variant: variant)
    }

    static func downsample(_ image: NSImage, pixelSize: Int, pointSize: CGFloat) -> NSImage? {
        let sourceSize = image.size
        guard pixelSize > 0, pointSize > 0, sourceSize.width > 0, sourceSize.height > 0,
              let rep = NSBitmapImageRep(
                  bitmapDataPlanes: nil,
                  pixelsWide: pixelSize, pixelsHigh: pixelSize,
                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }

        rep.size = NSSize(width: pointSize, height: pointSize)
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        let scale = pointSize / max(sourceSize.width, sourceSize.height)
        let width = sourceSize.width * scale
        let height = sourceSize.height * scale
        let rect = NSRect(x: (pointSize - width) / 2, y: (pointSize - height) / 2, width: width, height: height)

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        context.cgContext.clear(NSRect(origin: .zero, size: rep.size))
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)

        let thumbnail = NSImage(size: rep.size)
        thumbnail.cacheMode = .never
        thumbnail.addRepresentation(rep)
        return thumbnail
    }

    static func shouldSyncBundleIcon(bundleURL: URL, isWritable: Bool) -> Bool {
        bundleURL.pathExtension.lowercased() == "app" && isWritable
    }

    private static func syncWritableAppBundleIcon(variant: AppIconVariant) {
        let bundleURL = Bundle.main.bundleURL
        let bundlePath = bundleURL.path
        guard self.shouldSyncBundleIcon(
            bundleURL: bundleURL,
            isWritable: FileManager.default.isWritableFile(atPath: bundlePath))
        else {
            return
        }
        autoreleasepool {
            // Resetting to default clears custom Finder icon metadata so the built-in .icns is used.
            let icon = variant == .obsidian ? nil : self.loadVariantIconWithFallback(variant)
            _ = NSWorkspace.shared.setIcon(icon, forFile: bundlePath, options: [])
        }
    }

    private static func loadVariantIconWithFallback(_ variant: AppIconVariant) -> NSImage? {
        self.loadIcon(for: variant) ?? (variant == .obsidian ? nil : self.loadIcon(for: .obsidian))
    }

    private static func loadIcon(for variant: AppIconVariant) -> NSImage? {
        self.loadIcon(named: variant.assetName, fallbackFileName: variant.fallbackFileName)
    }

    private static func loadIcon(named name: String, fallbackFileName: String) -> NSImage? {
        // Bundle lookup keeps the source local instead of registering it in NSImage's named image cache.
        for bundle in AppResourceBundleLocator.candidateBundles() {
            if let image = bundle.image(forResource: NSImage.Name(name)) {
                image.cacheMode = .never
                return image
            }
        }

        let candidateRelativePaths = [
            "Assets.xcassets/\(name).imageset/\(fallbackFileName)",
            "Resources/Assets.xcassets/\(name).imageset/\(fallbackFileName)",
            fallbackFileName,
        ]

        for root in AppResourceBundleLocator.candidateResourceRoots() {
            for relativePath in candidateRelativePaths {
                let url = root.appendingPathComponent(relativePath, isDirectory: false)
                if let image = NSImage(contentsOf: url) {
                    return image
                }
            }
        }

        for bundle in AppResourceBundleLocator.candidateBundles() {
            for relativePath in candidateRelativePaths {
                let url = bundle.bundleURL.appendingPathComponent(relativePath, isDirectory: false)
                if let image = NSImage(contentsOf: url) {
                    return image
                }
            }
        }

        return nil
    }
}
