import Foundation
import Yams

/// Compare native documents without serializing credentials, endpoint URLs or provider options into the UI.
struct ConfigReview: Sendable {
    struct Changes: Sendable {
        let added: [String]
        let removed: [String]
        let modified: [String]

        init(_ before: [String: Node], _ after: [String: Node]) {
            added = after.keys.filter { before[$0] == nil }.sorted()
            removed = before.keys.filter { after[$0] == nil }.sorted()
            modified = before.keys.filter { after[$0] != nil && before[$0] != after[$0] }.sorted()
        }
    }

    let nodes: Changes
    let groups: Changes
    let providers: Changes
    let ruleProviders: Changes
    let changedSettings: [String]
    let rulesAdded: Int
    let rulesRemoved: Int
    let reordered: Bool
    let changedRules: [String]
    let otherChanges: Bool

    init(from: Data, to: Data) throws {
        func parse(_ data: Data) throws -> Node {
            guard let text = String(data: data, encoding: .utf8),
                  let node = try Yams.compose(yaml: text), node.mapping != nil else { throw QuickRuleError.invalidConfig }
            return node
        }
        func named(_ node: Node?) -> [String: Node] {
            var result: [String: Node] = [:]
            node?.sequence?.forEach { if let key = $0["name"]?.string { result[key] = $0 } }
            node?.mapping?.forEach { if let key = $0.key.string { result[key] = $0.value } }
            return result
        }
        let old = try parse(from), new = try parse(to)
        let previous = named(old["proxy-groups"]), next = named(new["proxy-groups"])
        groups = Changes(previous, next)
        nodes = Changes(named(old["proxies"]), named(new["proxies"]))
        providers = Changes(named(old["proxy-providers"]), named(new["proxy-providers"]))
        ruleProviders = Changes(named(old["rule-providers"]), named(new["rule-providers"]))
        let keys = ["hidden", "filter", "exclude-filter", "exclude-type", "use", "proxies"]
        changedSettings = groups.modified.compactMap { name in
            let oldGroup = previous[name], newGroup = next[name]
            let fields = keys.filter { oldGroup?[$0] != newGroup?[$0] }.map { key -> String in
                if key == "hidden" {
                    let hidden = newGroup?[key]?.string?.lowercased() == "true"
                    return "hidden → " + (hidden ? "true" : "false")
                }
                return (newGroup?[key] == nil ? "− " : oldGroup?[key] == nil ? "+ " : "Δ ") + key
            }
            return fields.isEmpty ? nil : Self.label(name) + " · " + fields.joined(separator: ", ")
        }
        let a = old["rules"]?.sequence?.compactMap(\.string) ?? []
        let b = new["rules"]?.sequence?.compactMap(\.string) ?? []
        // Match occurrences in order, including duplicates. Avoid a quadratic diff on large rule sets.
        func split(_ rules: [String], against other: [String]) -> (shared: [String], missing: [String]) {
            var remaining: [String: Int] = [:]
            for rule in other { remaining[rule, default: 0] += 1 }
            var shared: [String] = [], missing: [String] = []
            for rule in rules {
                if remaining[rule, default: 0] > 0 {
                    remaining[rule, default: 0] -= 1
                    shared.append(rule)
                } else { missing.append(rule) }
            }
            return (shared, missing)
        }
        let left = split(a, against: b), right = split(b, against: a)
        rulesAdded = right.missing.count
        rulesRemoved = left.missing.count
        reordered = left.shared != right.shared
        var details = left.missing.prefix(12).map { "− " + Self.label($0) }
        details += right.missing.prefix(12).map { "+ " + Self.label($0) }
        if reordered, let first = zip(left.shared, right.shared).first(where: { $0 != $1 }) {
            details.append("⇅ " + Self.label(first.0) + " → " + Self.label(first.1))
        }
        changedRules = details
        let covered: Set<String> = ["rules", "proxy-groups", "proxies", "proxy-providers", "rule-providers"]
        let allKeys = Set(old.mapping?.compactMap { $0.key.string } ?? []).union(new.mapping?.compactMap { $0.key.string } ?? [])
        otherChanges = allKeys.subtracting(covered).contains { old[$0] != new[$0] }
    }

    static func label(_ value: String) -> String {
        guard !value.contains("://"), !value.contains("@"), !value.contains("?"),
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return "•••" }
        return value.count > 120 ? String(value.prefix(120)) + "…" : value
    }
}

struct ConfigBackup: Sendable {
    let url: URL
    let modified: Date
    let size: Int

    static func list(for file: URL) throws -> [Self] {
        let prefix = ".\(file.lastPathComponent).miholens-backup-"
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]
        let files = try FileManager.default.contentsOfDirectory(at: file.deletingLastPathComponent(),
                                                               includingPropertiesForKeys: Array(keys))
        return files.compactMap { entry -> Self? in
            let name = entry.lastPathComponent
            guard name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
                  let info = try? entry.resourceValues(forKeys: keys), info.isRegularFile == true,
                  info.isSymbolicLink != true, let modified = info.contentModificationDate, let size = info.fileSize
            else { return nil }
            return Self(url: entry, modified: modified, size: size)
        }.sorted { $0.modified > $1.modified }
    }
}
