import Foundation
import Testing
@testable import MihoLens

struct ConfigReviewTests {
    @Test func comparesRulesNamesAndSettingsOnly() throws {
        let old = Data("""
        proxies: [{name: A, password: top-secret}]
        proxy-groups: [{name: Work, hidden: true, exclude-filter: test}]
        proxy-providers: {Feed: {url: 'https://secret.test/user'}}
        rules: [one, two, one, three]
        """.utf8)
        let new = Data("""
        proxies: [{name: B, password: new-secret}]
        proxy-groups: [{name: Work}]
        proxy-providers: {Feed: {url: 'https://secret.test/key'}}
        rules: [two, one, four]
        """.utf8)
        let diff = try ConfigReview(from: old, to: new)
        #expect(diff.reordered && diff.rulesAdded == 1 && diff.rulesRemoved == 2)
        #expect(diff.nodes.added == ["B"] && diff.nodes.removed == ["A"])
        #expect(diff.changedSettings == ["Work · hidden → false, − exclude-filter"])
        #expect(diff.providers.modified == ["Feed"])
        #expect(!String(describing: diff).contains("secret"))
        #expect(ConfigReview.label("https://secret.test/") == "•••")
    }

    @MainActor @Test func reviewChecksConflictAndRestoresWithNewBackup() async throws {
        let env = try NativeRuleTestEnvironment(systemProxy: SimulatedProxy())
        defer { env.model.cancelOwnedTasks(); env.clean() }
        env.model.controller = "127.0.0.1:1"
        let file = env.config
        let original = try Data(contentsOf: file)
        let next = Data("rules: ['MATCH,DIRECT']\n".utf8)
        let model = env.model
        do {
            _ = try await model.replaceNativeConfig(at: file, review: { _ in .cancel }) { next }
            Issue.record("Unexpected replacement")
        } catch is CancellationError {}
        #expect(try Data(contentsOf: file) == original)
        do {
            _ = try await model.replaceNativeConfig(at: file, review: { _ in
                try? next.write(to: file)
                return .replace
            }) { next }
            Issue.record("Concurrent edit ignored")
        } catch QuickRuleError.contextChanged {}
        #expect(try ConfigBackup.list(for: file).isEmpty)
        try original.write(to: file)
        let copied = try await model.replaceNativeConfig(at: file, review: { _ in .saveCopy }) { next }
        #expect(copied == .copied("personal-2.yaml"))
        #expect(try Data(contentsOf: file) == original)
        _ = try await model.replaceNativeConfig(at: file, review: { _ in .replace }) { next }
        let backup = try #require(ConfigBackup.list(for: file).first)
        let fake = file.deletingLastPathComponent().appendingPathComponent(".personal.yaml.miholens-backup-\(UUID())")
        try FileManager.default.createSymbolicLink(at: fake, withDestinationURL: backup.url)
        #expect(try ConfigBackup.list(for: file).count == 1)
        _ = try await model.replaceNativeConfig(at: file, fromSubscription: true, review: { _ in .replace }) {
            try Data(contentsOf: backup.url)
        }
        #expect(try Data(contentsOf: file) == original)
        #expect(try ConfigBackup.list(for: file).count == 2)
    }
}
