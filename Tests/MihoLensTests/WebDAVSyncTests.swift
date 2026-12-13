import Foundation
import os
import Testing
import Yams
@testable import MihoLens

private struct DAVTestTransport: WebDAVTransport {
    let handle: @Sendable (URLRequest) throws -> (Int, Data)
    func send(_ request: URLRequest, limit: Int) async throws -> (Data, HTTPURLResponse) {
        let (status, data) = try handle(request)
        return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!)
    }
}
private final class DAVTestPasswords: WebDAVPasswordStore, Sendable {
    let values = OSAllocatedUnfairLock(initialState: [String: String]())
    func read(account: String) throws -> String { values.withLock { $0[account] ?? "" } }
    func save(_ password: String, account: String) throws { values.withLock { $0[account] = password } }
}

@MainActor
struct WebDAVSyncTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dav-test-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false); return url
    }
    private func archive(_ files: [(String, String)], version: Int = 1) -> WebDAVBackup {
        WebDAVBackup(schemaVersion: version, createdAt: Date(timeIntervalSince1970: 1000), appVersion: "test", hostName: "Mac",
                     files: files.map { .init(name: $0.0, content: Data($0.1.utf8), localSections: []) })
    }

    @Test func backupAndRestoreKeepCredentialsOnTheirOwnMachine() async throws {
        let from = try folder(), to = try folder(); defer { for dir in [from,to] { try? FileManager.default.removeItem(at: dir) } }
        let name = "work.yaml", source = from.appendingPathComponent(name), local = to.appendingPathComponent(name)
        let yaml = "# comment-secret\nmode: global\nsecret: source-secret\nproxies: [{name: A, type: ss, password: node-secret}]\nproxy-providers: {cloud: {type: http, url: 'https://subscription.invalid/private-ticket'}}\n"
        try Data(yaml.utf8).write(to: source)
        for ignored in [".hidden.yml", "traffic.sqlite", "cache.json"] { try Data("hidden-secret".utf8).write(to: from.appendingPathComponent(ignored)) }
        try FileManager.default.createSymbolicLink(at: from.appendingPathComponent("link.yaml"), withDestinationURL: source)
        let backup = try WebDAVBackupStore().capture(directory: from, appVersion: "1", hostName: "A")
        #expect(backup.files.map(\.name) == [name]); let file = try #require(backup.files.first)
        let text = String(decoding: file.content, as: UTF8.self)
        for sensitive in ["source-secret", "node-secret", "private-ticket", "comment-secret"] { #expect(!text.contains(sensitive)) }
        #expect(Set(file.localSections) == ["secret", "proxies", "proxy-providers"])
        await #expect(throws: WebDAVError.missingLocal(name)) { try await WebDAVBackupStore().restore(backup, directory: to) }
        let old = Data(yaml.replacingOccurrences(of: "source-secret", with: "destination-secret").replacingOccurrences(of: "global", with: "rule").utf8)
        try old.write(to: local)
        let safety = try await WebDAVBackupStore().restore(WebDAVBackup.decode(backup.encoded()), directory: to)
        #expect(try Data(contentsOf: safety.appendingPathComponent(name)) == old)
        let result = try #require(try Yams.compose(yaml: String(contentsOf: local, encoding: .utf8)))
        #expect(result["mode"]?.string == "global" && result["secret"]?.string == "destination-secret")
        #expect((try FileManager.default.attributesOfItem(atPath: safety.path)[.posixPermissions] as? NSNumber)?.intValue == 0o700)
    }

    @Test func rejectsInvalidPathsDuplicatesVersionsAndOversizedBodies() throws {
        for name in ["../a.yml", "a/../b.yaml", "/abs.yaml", "a\\b.yml", "a..b.yml", "data.sqlite", ".secret.yml", "a\u{0}.yaml"] {
            #expect(throws: WebDAVError.fileName) { try archive([(name, "mode: rule")]).validate() }
        }
        #expect(throws: WebDAVError.fileName) { try archive([("A.yaml","mode: rule"),("a.yaml","mode: direct")]).validate() }
        #expect(throws: WebDAVError.version) { try archive([], version: 2).validate() }
        #expect(throws: WebDAVError.size) { try WebDAVBackup.decode(Data(repeating: 0, count: WebDAVBackup.maxArchiveBytes + 1)) }
        #expect(throws: WebDAVError.invalidBackup) { try archive([("a.yaml", "secret: remote-secret")]).validate() }
    }

    @Test func rollbackRestoresExactBytesRemovesNewFilesAndPreservesExternalEdits() async throws {
        let dest = try folder(); defer { try? FileManager.default.removeItem(at: dest) }
        let a = dest.appendingPathComponent("a.yaml"), b = dest.appendingPathComponent("b.yaml")
        let original = Data("# keep\nmode: rule\n".utf8); try original.write(to: a)
        let backup = archive([("a.yaml","mode: direct"),("b.yaml","mode: global")])
        var restoredRuntime = false
        await #expect(throws: WebDAVError.status(503)) {
            try await WebDAVBackupStore().restore(backup, directory: dest, apply: { throw WebDAVError.status(503) }, restoreRuntime: { restoredRuntime = true })
        }
        #expect(restoredRuntime && !FileManager.default.fileExists(atPath: b.path)); #expect(try Data(contentsOf: a) == original)
        let external = Data("mode: rule # concurrent".utf8)
        await #expect(throws: WebDAVError.conflict) {
            try await WebDAVBackupStore().restore(backup, directory: dest, didWrite: { url in
                if url == a { try? external.write(to: b) }
            })
        }
        #expect(try Data(contentsOf: a) == original); #expect(try Data(contentsOf: b) == external)
        try FileManager.default.removeItem(at: b); try FileManager.default.createSymbolicLink(at: b, withDestinationURL: a)
        await #expect(throws: WebDAVError.self) { try await WebDAVBackupStore().restore(backup, directory: dest) }
        #expect(try Data(contentsOf: a) == original)
    }

    @Test func panelSafetyMissingFolderLeavesWebDAVDraftAndServerUntouched() async throws {
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        let keychain = DAVTestPasswords()
        let service = WebDAVSyncService(transport: DAVTestTransport { request in
            calls.withLock { $0.append(request.httpMethod ?? "") }
            return (404, Data())
        }, passwords: keychain)
        let suite = "test.dav.\(UUID())", defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let saved = WebDAVSettings(serverURL: "https://saved.invalid/", remoteDirectory: "Saved", username: "user")
        try service.configure(saved, password: "saved-value", defaults: defaults)
        let credentials = keychain.values.withLock { $0 }
        let draft = WebDAVSettings(serverURL: "https://draft.invalid/", remoteDirectory: "New/Folder", username: "draft")
        await #expect(throws: WebDAVError.status(404)) { try await service.list(draft, password: "unsaved-value") }
        #expect(calls.withLock { $0 } == ["PROPFIND"])
        #expect(WebDAVSettings(defaults: defaults) == saved)
        #expect(keychain.values.withLock { $0 } == credentials)
    }

    @Test func DAVRequestsParseNamespacedPropertiesAndKeepCredentialsOutOfDefaults() async throws {
        let settings = WebDAVSettings(serverURL: "https://dav.invalid/dav/", remoteDirectory: "Mac/MihoLens", username: "user")
        #expect(try settings.directories().last?.absoluteString == "https://dav.invalid/dav/Mac/MihoLens/")
        let withoutSlash = WebDAVSettings(serverURL: "https://dav.invalid/dav", remoteDirectory: "Mac/MihoLens", username: "user")
        #expect(try withoutSlash.directories() == settings.directories())
        let backup = archive([("a.yml","mode: rule")]), bytes = try backup.encoded(), name = backup.remoteName
        #expect(WebDAVBackup.isBackupName(name))
        let seen = OSAllocatedUnfairLock(initialState: [String]())
        let xml = """
        <D:multistatus xmlns:D="DAV:"><D:response><D:href>/dav/Mac/MihoLens/\(name)</D:href>
        <D:propstat><D:prop><D:getcontentlength>99</D:getcontentlength><D:getlastmodified>Wed, 09 Dec 2026 12:00:00 GMT</D:getlastmodified></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>
        <D:propstat><D:prop><D:getcontentlength>444</D:getcontentlength></D:prop><D:status>HTTP/1.1 404 Not Found</D:status></D:propstat></D:response>
        <D:response><D:href>https://other.invalid/\(name)</D:href><D:propstat><D:prop/><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response></D:multistatus>
        """
        let transport = DAVTestTransport { request in
            let method = request.httpMethod ?? ""; seen.withLock { $0.append(method) }
            #expect(request.url?.host == "dav.invalid"); #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("user:fake-pass".utf8).base64EncodedString())
            switch method {
            case "MKCOL": return (request.url?.path.hasSuffix("Mac") == true ? 301 : 405, Data())
            case "PROPFIND": #expect(request.value(forHTTPHeaderField: "Depth") == "1"); return (207, Data(xml.utf8))
            case "PUT": #expect(request.httpBody == bytes && request.value(forHTTPHeaderField: "If-None-Match") == "*"); return (201, Data())
            case "GET": return (200, bytes)
            default: throw WebDAVError.invalidList
            }
        }
        let keychain = DAVTestPasswords(), service = WebDAVSyncService(transport: transport, passwords: keychain)
        let suite = "test.dav.\(UUID())", defaults = UserDefaults(suiteName: suite)!; defer { defaults.removePersistentDomain(forName: suite) }
        try service.configure(settings, password: "fake-pass", defaults: defaults)
        #expect(try keychain.read(account: settings.keychainAccount()) == "fake-pass")
        #expect(!String(describing: defaults.persistentDomain(forName: suite)).contains("fake-pass"))
        let list = try await service.list(settings, password: "fake-pass")
        #expect(list.count == 1 && list.first?.bytes == 99 && list.first?.modified != nil)
        try await service.upload(backup, settings: settings, password: "fake-pass")
        let downloaded = try await service.download(#require(list.first), settings: settings, password: "fake-pass")
        #expect(downloaded.files.first?.name == "a.yml")
        #expect(seen.withLock { $0 } == ["PROPFIND", "MKCOL", "MKCOL", "PUT", "GET"])
        #expect(throws: WebDAVError.address) { try WebDAVSettings(serverURL: "file:///tmp/local").directories() }
        #expect(throws: WebDAVError.address) { try WebDAVSettings(serverURL: "https://name:pass@dav.invalid/").directories() }
        #expect(throws: WebDAVError.directory) { try WebDAVSettings(serverURL: "https://dav.invalid", remoteDirectory: "../Mac").directories() }
        let denied = WebDAVSyncService(transport: DAVTestTransport { _ in (401, Data()) }, passwords: keychain)
        await #expect(throws: WebDAVError.status(401)) { try await denied.list(settings, password: "bad") }
    }
}

extension WebDAVSyncTests {
    @Test func customMarkerRoundTripsByIndexAndPreviewRejectsStaleFiles() async throws {
        let source = try folder(), dest = try folder()
        defer { for url in [source, dest] { try? FileManager.default.removeItem(at: url) } }
        let rules = "rules:\n  - MATCH,DIRECT # private-note\n  - MATCH,DIRECT # miholens:custom private-comment\n"
        let local = dest.appendingPathComponent("config.yaml")
        try Data(rules.utf8).write(to: source.appendingPathComponent("config.yaml"))
        try Data("rules:\n  - MATCH,DIRECT\n  - MATCH,DIRECT\n".utf8).write(to: local)
        let unchanged = dest.appendingPathComponent("same.yaml")
        for dir in [source, dest] { try Data("mode: rule\n".utf8).write(to: dir.appendingPathComponent("same.yaml")) }
        try Data("payload: [example.org]\n".utf8).write(to: source.appendingPathComponent("domains.yaml"))
        let store = WebDAVBackupStore()
        let backup = try store.capture(directory: source, appVersion: "1", hostName: "Mac")
        #expect(!backup.files.contains { String(decoding: $0.content, as: UTF8.self).contains("private-") })
        let plan = try await store.preview(WebDAVBackup.decode(backup.encoded()), directory: dest)
        #expect(plan.added == 1 && plan.overwritten == 1 && plan.unchanged == 1)
        #expect(plan.changes.filter(\.isRuleSet).count == 1)
        try Data("mode: direct\n".utf8).write(to: unchanged)
        await #expect(throws: WebDAVError.conflict) { try await store.restore(plan) }
        #expect(!FileManager.default.fileExists(atPath: dest.appendingPathComponent("domains.yaml").path))
        _ = try await store.restore(backup, directory: dest)
        let restored = try NativeRuleService(homeDirectory: dest).read(configURL: local)
        #expect(restored.entries.map(\.isCustom) == [false, true])
        let after = try await store.preview(backup, directory: dest)
        #expect(after.unchanged == 3)
    }

    @Test func previewListsMissingDependenciesAndRejectsMalformedRuleSets() async throws {
        let dest = try folder()
        defer { try? FileManager.default.removeItem(at: dest) }
        let store = WebDAVBackupStore()
        let backup = WebDAVBackup(schemaVersion: 1, createdAt: Date(), appVersion: "1", hostName: "Mac", files: [
            .init(name: "private.yaml", content: Data("mode: rule".utf8), localSections: ["secret"])
        ])
        let plan = try await store.preview(backup, directory: dest)
        #expect(plan.missingLocal == ["private.yaml"] && plan.changes.isEmpty)
        for yaml in ["payload: invalid", "payload: [1]", "payload: ['']", "payload: []\nmode: rule"] {
            let invalid = archive([("rules.yml", yaml)])
            await #expect(throws: WebDAVError.invalidBackup) { try await store.preview(invalid, directory: dest) }
        }
        let emptyRuleSet = archive([("empty-rules.yml", "payload:\n")])
        let emptyPlan = try await store.preview(emptyRuleSet, directory: dest)
        #expect(emptyPlan.changes.count == 1 && emptyPlan.changes[0].isRuleSet)
    }
}
