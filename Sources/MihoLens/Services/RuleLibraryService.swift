import Foundation
import Yams

enum RuleListSource: Hashable, Identifiable {
    case provider(String)
    case subrule(String)
    case remote(String)

    var id: Self { self }
    var name: String {
        switch self { case let .provider(value), let .subrule(value), let .remote(value): value }
    }
    var isSubrule: Bool {
        if case .subrule = self { return true }
        return false
    }
    var kindKey: String { isSubrule ? "ui.rule_list.subrule" : "ui.rule_list.provider" }
}

struct RuleLibraryContext: Identifiable {
    let id = UUID()
    let configURL: URL?
    let session: UUID
    let initial: RuleListSource?
}

struct RuleListSnapshot {
    enum Origin: String { case file, inline, subrule, http, remote, unsupported }
    let document: NativeRuleDocument?
    let source: RuleListSource
    let origin: Origin
    let behavior: String
    let format: String
    /// nil means unavailable, not an empty rule list.
    let entries: [String]?
    let lockReason: String?
    let provider: LocalRuleProvider?
    let controllerCount: Int?
    var writable: Bool { document != nil && entries != nil && lockReason == nil }
    var path: [String] {
        switch origin {
        case .inline: ["rule-providers", source.name, "payload"]
        case .subrule: ["sub-rules", source.name]
        default: ["payload"]
        }
    }

    func matchingIndices(_ term: String) -> [Int] {
        guard let entries else { return [] }
        let token = term.trimmed
        if token.isEmpty || source.name.localizedStandardContains(token) { return Array(entries.indices) }
        if token.hasPrefix("#"), let ordinal = Int(token.dropFirst()), ordinal > 0 {
            return entries.indices.contains(ordinal - 1) ? [ordinal - 1] : []
        }
        return entries.indices.filter { entries[$0].localizedStandardContains(token) }
    }

    /// A draft only. Never copy a remote collection into the local file without a separate save.
    func overrideDraft(at index: Int?, subscription: Bool, session: UUID, revision: UInt64) -> NativeRuleEditorContext? {
        guard let document, origin != .remote else { return nil }
        var raw = "DOMAIN,,DIRECT"
        if let index {
            guard let entries, entries.indices.contains(index) else { return nil }
            let value = entries[index]
            switch behavior {
            case "domain":
                if value.hasPrefix("+.") { raw = "DOMAIN-SUFFIX," + value.dropFirst(2) + ",DIRECT" }
                else if value.hasPrefix(".") { raw = "DOMAIN-WILDCARD,*" + value + ",DIRECT" }
                else { raw = (value.contains("*") || value.contains("?") ? "DOMAIN-WILDCARD," : "DOMAIN,") + value + ",DIRECT" }
            case "ipcidr":
                raw = (value.contains(":") ? "IP-CIDR6," : "IP-CIDR,") + value + ",DIRECT,no-resolve"
            case "classical": raw = Self.withPolicy(value)
            default: if source.isSubrule { raw = value }
            }
        }
        return .insertion(document: document, at: 0, raw: raw, isSubscription: subscription,
                          source: source.name + (index.map { " · #\($0 + 1)" } ?? ""), session: session, revision: revision)
    }

    static func withPolicy(_ input: String) -> String {
        var parts = input.components(separatedBy: ",")
        var options: [String] = []
        while let last = parts.last, parts.count > 2, ["src", "no-resolve"].contains(last.trimmed) {
            options.insert(parts.removeLast(), at: 0)
        }
        return (parts + ["DIRECT"] + options).joined(separator: ",")
    }
}

/// Reads only an explicitly configured, existing provider path inside the selected working directory.
/// No network fetch, subscription rewrite, generated-cache guessing, or provider download takes place.
struct RuleLibraryService {
    let homeDirectory: URL
    var activeConfig: URL?
    var activeData: Data?
    var running = false

    /// Never turn another profile's HTTP cache or file provider into an editable local list.
    /// Include the in-memory applied baseline: its file may since have changed or been removed.
    func exclusivelyOwned(_ target: URL, by name: String, config: URL, original: Data) -> Bool {
        let home = homeDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let selected = config.standardizedFileURL.resolvingSymlinksInPath()
        let folder = selected.deletingLastPathComponent()
        let canonical = target.standardizedFileURL.resolvingSymlinksInPath()
        guard target.standardizedFileURL == canonical, canonical.path.hasPrefix(home.path + "/"),
              canonical != selected, !running || (activeConfig != nil && activeData != nil),
              let profiles = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                           options: [.skipsHiddenFiles]) else { return false }
        func permits(_ bytes: Data, ownProfile: Bool) -> Bool {
            guard let text = String(data: bytes, encoding: .utf8),
                  let metadata = try? Yams.load(yaml: text) as? [String: Any] else { return false }
            var owner = false
            for key in ["rule-providers", "proxy-providers"] {
                guard let raw = metadata[key], !(raw is NSNull) else { continue }
                guard let definitions = raw as? [String: [String: Any]] else { return false }
                for (id, definition) in definitions {
                    guard let path = definition["path"] as? String, !path.isEmpty else { continue }
                    let absolute = (path.hasPrefix("/") ? URL(fileURLWithPath: path) : home.appendingPathComponent(path))
                        .standardizedFileURL
                    guard absolute.resolvingSymlinksInPath() == canonical else { continue }
                    guard ownProfile, key == "rule-providers", id == name, definition["type"] as? String == "file",
                          absolute == canonical else { return false }
                    owner = true
                }
            }
            return !ownProfile || owner
        }
        guard permits(original, ownProfile: true) else { return false }
        if let activeConfig, let activeData, !permits(activeData, ownProfile: activeConfig == selected) { return false }
        for profile in profiles where ["yaml", "yml"].contains(profile.pathExtension.lowercased()) {
            guard profile.standardizedFileURL != selected else { continue }
            guard let values = try? profile.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true, profile.standardizedFileURL != canonical,
                  let bytes = try? Data(contentsOf: profile), permits(bytes, ownProfile: false) else { return false }
        }
        return true
    }

    func load(_ source: RuleListSource, document: NativeRuleDocument?, controllerCount: Int? = nil) throws -> RuleListSnapshot {
        var origin = RuleListSnapshot.Origin.unsupported
        var behavior = ""
        var format = ""
        func result(_ entries: [String]? = nil, _ reason: String? = nil, file: LocalRuleProvider? = nil) -> RuleListSnapshot {
            RuleListSnapshot(document: document, source: source, origin: origin, behavior: behavior, format: format,
                             entries: entries, lockReason: reason, provider: file, controllerCount: controllerCount)
        }
        if case .remote = source {
            origin = .remote
            return result(nil, "ui.rule_list.remote_locked")
        }
        guard let document, let text = String(data: document.originalData, encoding: .utf8),
              let root = try Yams.load(yaml: text) as? [String: Any] else { throw QuickRuleError.contextChanged }
        let name = source.name
        let local = FileManager.default.isWritableFile(atPath: document.configURL.path)
        if source.isSubrule {
            origin = .subrule
            format = "yaml"
            guard let rules = (root["sub-rules"] as? [String: Any])?[name] as? [String] else {
                return result(nil, "ui.rule_list.format_locked")
            }
            return result(rules, local ? nil : "ui.rule_list.read_only")
        }
        guard let definitions = root["rule-providers"] as? [String: Any],
              let definition = definitions[name] as? [String: Any] else { throw QuickRuleError.contextChanged }
        behavior = (definition["behavior"] as? String ?? "").lowercased()
        format = (definition["format"] as? String ?? "yaml").lowercased()
        let type = (definition["type"] as? String ?? "").lowercased()
        origin = .init(rawValue: type) ?? .unsupported
        guard ["file", "http", "inline"].contains(type), ["yaml", "text"].contains(format),
              ["domain", "ipcidr", "classical"].contains(behavior) else { return result(nil, "ui.rule_list.format_locked") }
        if origin == .inline {
            guard let payload = definition["payload"] as? [String] else { return result(nil, "ui.rule_list.format_locked") }
            return result(payload, local ? nil : "ui.rule_list.read_only")
        }
        guard let path = definition["path"] as? String, !path.trimmed.isEmpty else { return result(nil, "ui.rule_list.no_file") }
        let home = homeDirectory.standardizedFileURL.resolvingSymlinksInPath()
        func resolved(_ value: String) -> URL {
            (value.hasPrefix("/") ? URL(fileURLWithPath: value) : home.appendingPathComponent(value)).standardizedFileURL
        }
        let location = resolved(path)
        let url = location.resolvingSymlinksInPath()
        let configURL = document.configURL.standardizedFileURL.resolvingSymlinksInPath()
        guard url.path.hasPrefix(home.path + "/"), url != configURL,
              !(url.deletingLastPathComponent() == configURL.deletingLastPathComponent()
                && ["yaml", "yml"].contains(url.pathExtension.lowercased())),
              !url.path.dropFirst(home.path.count + 1).split(separator: "/").contains(where: { $0.hasPrefix(".") }),
              !["logs", "state", "icon", "core", "bin"].contains(url.path.dropFirst(home.path.count + 1).split(separator: "/").first.map(String.init) ?? "")
        else { return result(nil, "ui.rule_list.unsafe_path") }
        guard let stat = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              stat.isRegularFile == true, let size = stat.fileSize else { return result(nil, "ui.rule_list.no_file") }
        guard size <= 32 * 1024 * 1024 else { return result(nil, "ui.rule_list.oversize") }
        guard let data = try? Data(contentsOf: url), let string = String(data: data, encoding: .utf8) else {
            return result(nil, "ui.rule_list.no_file")
        }
        let entries: [String]
        if format == "text" {
            entries = try ProviderText(data: data).values
        } else if let payload = (try? Yams.load(yaml: string) as? [String: Any])?["payload"] as? [String] {
            entries = payload
        } else { return result(nil, "ui.rule_list.format_locked") }
        if origin == .http { return result(entries, "ui.rule_list.http_locked") }
        guard location == url, FileManager.default.isWritableFile(atPath: url.path),
              exclusivelyOwned(url, by: name, config: document.configURL, original: document.originalData),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attrs[.referenceCount] as? NSNumber)?.intValue == 1
        else { return result(entries, "ui.rule_list.read_only") }
        let targets = document.entries.compactMap { entry -> String? in
            guard let syntax = entry.syntax, syntax.type == "RULE-SET", syntax.payload == name else { return nil }
            return syntax.target
        }
        let provider = LocalRuleProvider(name: name, url: url, behavior: behavior, format: format,
                                         policies: Array(Set(targets)).sorted(), originalData: data)
        return result(entries, file: provider)
    }

    func prepare(_ snapshot: RuleListSnapshot, change: RuleListChange) throws -> NativeRuleEdit {
        guard snapshot.writable, let document = snapshot.document, let values = snapshot.entries,
              try Data(contentsOf: document.configURL) == document.originalData else { throw QuickRuleError.contextChanged }
        let current = try load(snapshot.source, document: document)
        guard current.writable, current.origin == snapshot.origin, current.provider == snapshot.provider,
              current.entries == values else { throw QuickRuleError.contextChanged }
        if let value = change.value {
            try validate(value, snapshot: current, document: document)
        }
        let target = current.provider?.url ?? document.configURL.standardizedFileURL.resolvingSymlinksInPath()
        let old = current.provider?.originalData ?? document.originalData
        let updated: Data
        if current.origin == .file, current.format == "text" {
            updated = try ProviderText(data: old).applying(change)
        } else {
            updated = try NativeRuleListEditor.yaml(old, path: current.path, values: values, change: change)
        }
        return NativeRuleEdit(configURL: document.configURL, originalConfig: document.originalData,
                              targetURL: target, originalData: old, updatedData: updated, provider: current.provider)
    }

    private func validate(_ value: String, snapshot: RuleListSnapshot, document: NativeRuleDocument) throws {
        if snapshot.origin == .subrule {
            try NativeRuleService(homeDirectory: homeDirectory).validate(raw: value, document: document)
            return
        }
        guard value == value.trimmed, !value.isEmpty, !value.hasPrefix("#"), !value.hasPrefix("//") else {
            throw QuickRuleError.invalidRuleText
        }
        switch snapshot.behavior {
        case "domain":
            guard !value.contains(where: \.isWhitespace), !value.contains(","), !value.contains("/"), !value.contains("#")
            else { throw QuickRuleError.invalidRuleText }
        case "ipcidr":
            guard value.contains("/"), QuickRuleTarget.parse(value)?.type.isIP == true else { throw QuickRuleError.invalidRuleText }
        case "classical":
            guard let parsed = NativeRuleSyntax(raw: RuleListSnapshot.withPolicy(value)),
                  !["SUB-RULE", "RULE-SET", "MATCH"].contains(parsed.type), !parsed.payload.isEmpty
            else { throw QuickRuleError.invalidRuleText }
        default: throw QuickRuleError.invalidRuleText
        }
    }

    /// Physical line identity is retained separately from the displayed ordinal. Do not remove
    /// a sibling with the same text, or rewrite stand-alone comments and blank lines.
    private struct ProviderText {
        private(set) var lines: [String]
        let newline: String
        let indices: [Int]
        let values: [String]

        init(data: Data) throws {
            guard let text = String(data: data, encoding: .utf8) else { throw NativeRuleListEditor.Failure.unsafeLayout }
            let separator = text.contains("\r\n") ? "\r\n" : "\n"
            let parts = text.components(separatedBy: separator)
            guard !parts.contains(where: { $0.contains(where: \.isNewline) }), !text.hasPrefix("\u{feff}")
            else { throw NativeRuleListEditor.Failure.unsafeLayout }
            newline = separator
            lines = parts
            let rows = parts.indices.filter {
                let trimmed = parts[$0].trimmed
                return !trimmed.isEmpty && !trimmed.hasPrefix("#") && !trimmed.hasPrefix("//")
            }
            indices = rows
            values = rows.map { Self.content(parts[$0]).trimmed }
        }

        private static func content(_ line: String) -> String {
            guard let hash = line.firstIndex(of: "#"), hash != line.startIndex, line[line.index(before: hash)].isWhitespace else {
                return line
            }
            return String(line[..<hash])
        }

        func applying(_ change: RuleListChange) throws -> Data {
            let expected = try change.applying(to: values)
            var lines = lines
            switch change {
            case let .insert(index, value):
                let row = index == indices.count ? (indices.last.map { $0 + 1 } ?? (lines.count - (lines.last == "" ? 1 : 0))) : indices[index]
                lines.insert(value, at: row)
            case let .replace(index, value):
                let row = indices[index]
                let original = lines[row]
                guard let range = original.range(of: values[index], options: .literal) else { throw NativeRuleListEditor.Failure.unsafeLayout }
                lines[row].replaceSubrange(range, with: value)
            case let .remove(index):
                lines.remove(at: indices[index])
            }
            let data = Data(lines.joined(separator: newline).utf8)
            guard try ProviderText(data: data).values == expected else { throw NativeRuleListEditor.Failure.unsafeLayout }
            return data
        }
    }
}
