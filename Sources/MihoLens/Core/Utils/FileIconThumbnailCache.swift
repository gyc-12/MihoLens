import AppKit

@MainActor
enum FileIconThumbnailCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        return cache
    }()

    static func icon(forFile path: String, pixelSize: Int = 48) -> NSImage? {
        guard pixelSize > 0 else { return nil }
        let key = "\(pixelSize):\(path)" as NSString
        if let image = self.cache.object(forKey: key) { return image }

        let image = autoreleasepool {
            BrandIcon.downsample(
                NSWorkspace.shared.icon(forFile: path), pixelSize: pixelSize, pointSize: CGFloat(pixelSize) / 2)
        }
        if let image { self.cache.setObject(image, forKey: key) }
        return image
    }

    static func clear() {
        self.cache.removeAllObjects()
    }
}
