import Darwin
import Foundation
import Yams

struct WebDAVBackup: Codable, Sendable {
    struct File: Codable, Sendable {
        let name: String
        let content: Data
        let localSections: [String]
    }
    let schemaVersion: Int
    let createdAt: Date
    let appVersion: String
    let hostName: String
    let files: [File]
    static let maxArchiveBytes = 24 * 1024 * 1024
    static let maxFileBytes = 4 * 1024 * 1024
    static let maxTotalBytes = 16 * 1024 * 1024
    static let maxFiles = 128

    var remoteName: String {
        let date = DateFormatter(); date.locale = Locale(identifier: "en_US_POSIX"); date.timeZone = TimeZone(secondsFromGMT: 0)
        date.dateFormat = "yyyyMMdd-HHmmss"
        return "miholens-backup-\(date.string(from: createdAt)).json"
    }
    static func isBackupName(_ name: String) -> Bool {
        name.utf8.count == 36 && name.range(of: #"^miholens-backup-[0-9]{8}-[0-9]{6}\.json$"#, options: .regularExpression) != nil
    }
    static func isConfigName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 255 && !name.hasPrefix(".") && !name.contains("..") &&
            name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil &&
            ["yaml", "yml"].contains((name as NSString).pathExtension.lowercased())
    }

    func validate() throws {
        guard schemaVersion == 1 else { throw WebDAVError.version }
        guard !files.isEmpty else { throw WebDAVError.empty }
        guard files.count <= Self.maxFiles, hostName.utf8.count <= 512, appVersion.utf8.count <= 128 else { throw WebDAVError.size }
        var total = 0, names = Set<String>()
        for file in files {
            guard Self.isConfigName(file.name), names.insert(file.name.precomposedStringWithCanonicalMapping.lowercased()).inserted else { throw WebDAVError.fileName }
            total += file.content.count
            guard file.content.count <= Self.maxFileBytes, total <= Self.maxTotalBytes, file.localSections.count <= 256 else { throw WebDAVError.size }
            let root = try PortableMihomoYAML.document(file.content)
            guard file.localSections.allSatisfy({ PortableMihomoYAML.knownKeys.contains($0) && root[$0] == nil }),
                  root.allSatisfy({ PortableMihomoYAML.canExport($0.key, $0.value) }) else { throw WebDAVError.invalidBackup }
        }
    }
    func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= Self.maxArchiveBytes else { throw WebDAVError.size }
        return data
    }
    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maxArchiveBytes else { throw WebDAVError.size }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        guard let backup = try? decoder.decode(Self.self, from: data) else { throw WebDAVError.invalidBackup }
        try backup.validate(); return backup
    }
}

private enum PortableMihomoYAML {
    private static let portableKeys = Set("port socks-port mixed-port redir-port tproxy-port allow-lan bind-address lan-allowed-ips lan-disallowed-ips skip-auth-prefixes mode log-level ipv6 external-controller unified-delay tcp-concurrent find-process-mode keep-alive-interval keep-alive-idle disable-keep-alive interface-name routing-mark inbound-tfo inbound-mptcp geodata-mode geodata-loader geo-auto-update geo-update-interval geosite-matcher global-client-fingerprint profile dns hosts tun sniffer rules sub-rules proxies proxy-groups proxy-providers rule-providers payload ntp experimental listeners tunnels".split(separator: " ").map(String.init))
    private static let privateKeys: Set<String> = ["secret", "authentication", "external-controller-tls", "external-ui-url", "geox-url", "tls", "tuic-server", "ss-config", "vmess-config"]
    static let knownKeys = portableKeys.union(privateKeys)

    static func document(_ data: Data) throws -> [String: Any] {
        guard data.count <= WebDAVBackup.maxFileBytes else { throw WebDAVError.size }
        guard let text = String(data: data, encoding: .utf8), let node = try? Yams.compose(yaml: text), node.mapping != nil else { throw WebDAVError.invalidBackup }
        var nodes = 0, bytes = 0
        func check(_ node: Node, depth: Int) throws {
            nodes += 1
            guard nodes <= 150_000, depth <= 64 else { throw WebDAVError.size }
            switch node {
            case let .mapping(map):
                var keys = Set<String>()
                for (key, value) in map {
                    guard let name = key.string, keys.insert(name).inserted else { throw WebDAVError.invalidBackup }
                    try check(key, depth: depth + 1); try check(value, depth: depth + 1)
                }
            case let .sequence(seq): for child in seq { try check(child, depth: depth + 1) }
            case let .scalar(scalar): bytes += scalar.string.utf8.count
            case .alias: throw WebDAVError.invalidBackup
            }
            guard bytes <= WebDAVBackup.maxFileBytes else { throw WebDAVError.size }
        }
        try check(node, depth: 0)
        guard let map = node.any as? [String: Any] else { throw WebDAVError.invalidBackup }
        return map
    }

    static func canExport(_ key: String, _ value: Any) -> Bool {
        guard portableKeys.contains(key) else { return false }
        return !containsCredential(value, provider: key == "proxy-providers" || key == "rule-providers")
    }
    private static func containsCredential(_ value: Any, provider: Bool) -> Bool {
        if let map = value as? [String: Any] {
            return map.contains { key, child in
                let k = key.lowercased().filter(\.isLetter)
                let sensitive = ["passw", "passwd", "secret", "token", "auth", "uuid", "key", "credential", "header", "cookie", "certificat", "shortid", "username", "clientid", "apisecret"]
                return sensitive.contains(where: k.contains) || ["psk", "users", "accounts", "pluginopts", "obfsopts"].contains(k)
                    || (provider && k == "url") || containsCredential(child, provider: provider)
            }
        }
        if let list = value as? [Any] { return list.contains { containsCredential($0, provider: provider) } }
        guard let string = value as? String else { return false }
        if string.contains("://") {
            guard let url = URLComponents(string: string), ["http", "https", "tls", "quic"].contains(url.scheme?.lowercased()),
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
                  ["", "/", "/dns-query", "/generate_204"].contains(url.path) else { return true }
        }
        return ["-----begin ", "bearer ", "basic ", "password=", "token=", "secret="].contains { string.localizedCaseInsensitiveContains($0) }
    }
    static func encode(_ root: [String: Any], custom: Set<Int>) throws -> Data {
        let text = try Yams.dump(object: root, width: -1, allowUnicode: true)
        guard !custom.isEmpty else { return Data(text.utf8) }
        guard let nodes = try Yams.compose(yaml: text)?["rules"]?.sequence else { throw WebDAVError.invalidBackup }
        var lines = text.components(separatedBy: "\n")
        for (index, node) in nodes.enumerated() where custom.contains(index) {
            guard let line = node.mark?.line, lines.indices.contains(line - 1) else { throw WebDAVError.invalidBackup }
            lines[line - 1] += " # " + NativeRuleService.customMarker
        }
        let data = Data(lines.joined(separator: "\n").utf8)
        guard try NativeRuleService.customIndices(data: data, rules: root["rules"] as? [String] ?? []) == custom else {
            throw WebDAVError.invalidBackup
        }
        return data
    }

    static func portable(_ data: Data, name: String) throws -> WebDAVBackup.File {
        let root = try document(data)
        let shared = root.filter { canExport($0.key, $0.value) }
        let kept = root.keys.filter { shared[$0] == nil && knownKeys.contains($0) }.sorted()
        let custom = try NativeRuleService.customIndices(data: data, rules: shared["rules"] as? [String] ?? [])
        return try .init(name: name, content: encode(shared, custom: custom), localSections: kept)
    }
    static func merged(_ file: WebDAVBackup.File, original: Data?) throws -> Data {
        let local = try original.map(document) ?? [:]
        guard file.localSections.allSatisfy({ local[$0] != nil }) else { throw WebDAVError.missingLocal(file.name) }
        var restored = try document(file.content)
        for (key, value) in local where file.localSections.contains(key) || !canExport(key, value) { restored[key] = value }
        let rules = restored["rules"] as? [String] ?? []
        let keepLocalRules = file.localSections.contains("rules") || local["rules"].map { !canExport("rules", $0) } == true
        let source = keepLocalRules ? (original ?? file.content) : file.content
        let custom = try NativeRuleService.customIndices(data: source, rules: rules)
        if let original, NSDictionary(dictionary: restored).isEqual(to: local),
           try NativeRuleService.customIndices(data: original, rules: rules) == custom { return original }
        let yaml = try encode(restored, custom: custom)
        // Disabled provider definitions are local metadata stored as YAML comments; keep their private values on this Mac.
        if let original, let text = String(data: original, encoding: .utf8),
           let start = text.range(of: "# miholens:disabled-proxy-providers begin"),
           let end = text.range(of: "# miholens:disabled-proxy-providers end", range: start.upperBound..<text.endIndex) {
            return Data((String(text[start.lowerBound..<end.upperBound]) + "\n").utf8) + yaml
        }
        return yaml
    }
}

struct WebDAVBackupStore {
    func capture(directory: URL, date: Date = Date(), appVersion: String, hostName: String) throws -> WebDAVBackup {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isHiddenKey]
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
        var files: [WebDAVBackup.File] = [], total = 0
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where WebDAVBackup.isConfigName(url.lastPathComponent) {
            let flags = try url.resourceValues(forKeys: keys)
            guard flags.isRegularFile == true, flags.isSymbolicLink != true, flags.isHidden != true else { continue }
            guard files.count < WebDAVBackup.maxFiles, let bytes = try Self.readFile(url) else { throw WebDAVError.size }
            total += bytes.count; guard total <= WebDAVBackup.maxTotalBytes else { throw WebDAVError.size }
            files.append(try PortableMihomoYAML.portable(bytes, name: url.lastPathComponent))
        }
        let result = WebDAVBackup(schemaVersion: 1, createdAt: date, appVersion: appVersion, hostName: hostName, files: files)
        try result.validate(); return result
    }

    struct Change: Sendable {
        let url: URL
        let original: Data?
        let updated: Data
        let isRuleSet: Bool
    }

    struct Preview: Sendable {
        let directory: URL
        let createdAt: Date
        let hostName: String
        let files: [Change]
        let missingLocal: [String]
        var changes: [Change] { files.filter { $0.original != $0.updated } }
        var added: Int { files.filter { $0.original == nil }.count }
        var overwritten: Int { changes.count - added }
        var unchanged: Int { files.count - changes.count }
    }

    func preview(_ backup: WebDAVBackup, directory: URL) async throws -> Preview {
        try backup.validate()
        var missing: [String] = []
        var changes: [Change] = [], originalBytes = 0
        for file in backup.files {
            let url = directory.appendingPathComponent(file.name)
            let old = try Self.readFile(url)
            originalBytes += old?.count ?? 0
            guard originalBytes <= WebDAVBackup.maxTotalBytes else { throw WebDAVError.size }
            try Task.checkCancellation()
            let next: Data
            do { next = try PortableMihomoYAML.merged(file, original: old) }
            catch WebDAVError.missingLocal { missing.append(file.name); continue }
            let root = try PortableMihomoYAML.document(next)
            let isRuleSet = root["payload"] != nil
            if isRuleSet {
                let validPayload: Bool = if root["payload"] is NSNull {
                    true
                } else if let rules = root["payload"] as? [String] {
                    rules.allSatisfy { !$0.trimmed.isEmpty }
                } else {
                    false
                }
                guard root.count == 1, validPayload else { throw WebDAVError.invalidBackup }
            } else if root.isEmpty { throw WebDAVError.invalidBackup }
            changes.append(.init(url: url, original: old, updated: next, isRuleSet: isRuleSet))
        }
        return Preview(directory: directory, createdAt: backup.createdAt, hostName: backup.hostName,
                       files: changes, missingLocal: missing)
    }

    func validateCandidates(_ changes: [Change], core: any MihomoControlling) async throws {
        var temporary: [URL] = []
        defer { temporary.forEach { try? FileManager.default.removeItem(at: $0) } }
        var staged: [URL: URL] = [:]
        for change in changes {
            let url = change.url.deletingLastPathComponent().appendingPathComponent(".miholens-check-\(UUID()).yaml")
            staged[change.url.standardizedFileURL.resolvingSymlinksInPath()] = url
            temporary.append(url)
            if change.isRuleSet { try Self.writePrivate(change.updated, to: url) }
        }
        for change in changes where !change.isRuleSet {
            try Task.checkCancellation()
            guard let url = staged[change.url.standardizedFileURL.resolvingSymlinksInPath()] else { throw WebDAVError.conflict }
            let home = MihomoProcessManager.resolveWorkingDirectoryURL(configPath: change.url.path)
            var root = try PortableMihomoYAML.document(change.updated)
            var redirected = false
            for section in ["rule-providers", "proxy-providers"] {
                guard var definitions = root[section] as? [String: [String: Any]] else { continue }
                for (name, definition) in definitions where definition["type"] as? String == "file" {
                    guard let path = definition["path"] as? String else { continue }
                    let original = URL(fileURLWithPath: path, relativeTo: home).absoluteURL.standardizedFileURL.resolvingSymlinksInPath()
                    if let candidate = staged[original] {
                        definitions[name]?["path"] = candidate.path
                        redirected = true
                    }
                }
                root[section] = definitions
            }
            let bytes = try redirected ? PortableMihomoYAML.encode(root, custom: []) : change.updated
            try Self.writePrivate(bytes, to: url)
        }
        for change in changes where !change.isRuleSet {
            try Task.checkCancellation()
            guard let url = staged[change.url.standardizedFileURL.resolvingSymlinksInPath()] else { throw WebDAVError.conflict }
            try await core.validateConfig(configPath: url.path)
        }
    }

    func restore(_ backup: WebDAVBackup, directory: URL,
                 didWrite: @MainActor (URL) -> Void = { _ in },
                 apply: @MainActor () async throws -> Void = {},
                 restoreRuntime: @MainActor () async throws -> Void = {}) async throws -> URL {
        let plan = try await preview(backup, directory: directory)
        return try await restore(plan, didWrite: didWrite, apply: apply, restoreRuntime: restoreRuntime)
    }

    /// Spans the core reload so a failed apply can restore both files and the former runtime payload.
    func restore(_ plan: Preview, validate: @MainActor ([Change]) async throws -> Void = { _ in },
                 didWrite: @MainActor (URL) -> Void = { _ in },
                 apply: @MainActor () async throws -> Void = {},
                 restoreRuntime: @MainActor () async throws -> Void = {}) async throws -> URL {
        if let name = plan.missingLocal.first { throw WebDAVError.missingLocal(name) }
        let directory = plan.directory
        let manager = FileManager.default
        let changes = plan.changes
        try await validate(changes)
        try Task.checkCancellation()
        for file in plan.files {
            guard try Self.readFile(file.url) == file.original else { throw WebDAVError.conflict }
        }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let safety = directory.appendingPathComponent(".miholens-restore-\(stamp)-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: safety, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        for change in changes {
            if let original = change.original { try Self.writePrivate(original, to: safety.appendingPathComponent(change.url.lastPathComponent)) }
        }
        let newNames = changes.filter { $0.original == nil }.map(\.url.lastPathComponent)
        try Self.writePrivate(try JSONEncoder().encode(newNames), to: safety.appendingPathComponent(".created-files.json"))
        var written: [Change] = [], attemptedApply = false
        do {
            for change in changes {
                try Task.checkCancellation()
                guard try Self.readFile(change.url) == change.original else { throw WebDAVError.conflict }
                try Self.replace(change.updated, at: change.url, creating: change.original == nil)
                written.append(change)
                await didWrite(change.url)
            }
            try Task.checkCancellation()
            for file in plan.files {
                guard try Self.readFile(file.url) == file.updated else { throw WebDAVError.conflict }
            }
            attemptedApply = true
            try await apply()
        } catch {
            let failure = error
            var recovered = true
            for change in written.reversed() {
                do {
                    guard try Self.readFile(change.url) == change.updated else { throw WebDAVError.conflict }
                    if let original = change.original { try Self.replace(original, at: change.url, creating: false) }
                    else { try manager.removeItem(at: change.url) }
                    await didWrite(change.url)
                } catch { recovered = false }
            }
            if attemptedApply { do { try await restoreRuntime() } catch { recovered = false } }
            guard recovered else { throw WebDAVError.recovery(safety.path) }
            throw failure
        }
        return safety
    }

    private static func readFile(_ url: URL) throws -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0, errno == ENOENT { return nil }
        guard fd >= 0 else { throw WebDAVError.conflict }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw WebDAVError.fileName }
        guard info.st_size <= WebDAVBackup.maxFileBytes else { throw WebDAVError.size }
        var data = Data()
        while let chunk = try file.read(upToCount: 64 * 1024), !chunk.isEmpty {
            guard data.count + chunk.count <= WebDAVBackup.maxFileBytes else { throw WebDAVError.size }
            data.append(chunk)
        }
        return data
    }
    private static func writePrivate(_ data: Data, to url: URL) throws {
        let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw WebDAVError.conflict }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
    }
    private static func replace(_ data: Data, at url: URL, creating: Bool) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".miholens-write-\(UUID())")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try writePrivate(data, to: temporary)
        let status = creating ? link(temporary.path, url.path) : rename(temporary.path, url.path)
        guard status == 0 else { throw WebDAVError.conflict }
    }
}
