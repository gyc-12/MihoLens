import Foundation
import Testing

@testable import MihoLens

struct ProductIdentityTests {
    @Test func firstLaunchUsesAnIndependentHomeAndTemplate() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let directories = WorkingDirectoryManager(homeDirectory: home)
        try directories.bootstrapDirectories()
        let support = home.appendingPathComponent("Library/Application Support")
        #expect(try FileManager.default.contentsOfDirectory(atPath: support.path) == ["MihoLens"])
        #expect(directories.managedMihomoBinaryURL.path == support.appendingPathComponent("MihoLens/core/mihomo").path)
        #expect(AppResourceBundleLocator.bundledConfigTemplateURL()?.lastPathComponent == "MihoLens.yaml")
        #expect(WebDAVSettings(serverURL: "https://example.invalid").remoteDirectory == "MihoLens")
    }

    @Test func stableReleaseSupersedesMatchingPreviewOnlyOnce() {
        #expect(AppSemanticVersion.isNewerRelease(tagName: "v0.1.0", than: "0.1.0-beta.1"))
        #expect(!AppSemanticVersion.isNewerRelease(tagName: "v0.1.0", than: "0.1.0"))
        #expect(!AppSemanticVersion.isNewerRelease(tagName: "v0.1.0", than: "0.2.0-beta.1"))
        #expect(AppSemanticVersion.isNewerRelease(tagName: "v0.1.1", than: "0.1.0"))
    }
}
