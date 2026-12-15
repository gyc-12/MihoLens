import Foundation
import Yams

/// The scalar fields this editor may write. Reformatting a whole user
/// profile would drop comments and aliases; patch the requested scalar tokens instead.
enum NativeCoreSettingsService {
    static let keys: Set<String> = ["allow-lan", "ipv6", "tcp-concurrent"]
    static let portKeys: Set<String> = ["port", "socks-port", "mixed-port", "redir-port", "tproxy-port"]
    static let profileLoadKeys = keys.union(portKeys).union([
        "mode", "log-level", "tun", "sniffing", "find-process-mode", "bind-address", "lan-allowed-ips", "lan-disallowed-ips", "skip-auth-prefixes",
    ])

    enum Failure: Error { case unsupportedYAML, notApplied, networkReview, lastProxyPort }

    /// An unattended subscription replacement may turn off sharing, but it must not enable
    /// traffic capture or silently change an exposed LAN listener. Keep both versions intact.
    static func validateSubscriptionChange(from previous: Data, to replacement: Data) throws {
        func profile(_ bytes: Data) throws -> [String: Any] {
            guard let text = String(data: bytes, encoding: .utf8),
                  let dictionary = try Yams.load(yaml: text) as? [String: Any] else { throw QuickRuleError.invalidConfig }
            return dictionary
        }
        let before = try profile(previous), after = try profile(replacement)
        let oldTun = (before["tun"] as? [String: Any])?["enable"] as? Bool ?? false
        let newTun = (after["tun"] as? [String: Any])?["enable"] as? Bool ?? false
        if !oldTun && newTun { throw Failure.networkReview }
        guard after["allow-lan"] as? Bool == true else { return }
        guard before["allow-lan"] as? Bool == true else { throw Failure.networkReview }
        let bindingKeys = portKeys.union(["bind-address", "lan-allowed-ips", "lan-disallowed-ips", "skip-auth-prefixes"])
        let old = before.filter { bindingKeys.contains($0.key) }
        let new = after.filter { bindingKeys.contains($0.key) }
        guard NSDictionary(dictionary: old).isEqual(to: new) else { throw Failure.networkReview }
    }

    static func prepare(key: String, value: Bool, url: URL, data: Data) throws -> NativeRuleEdit {
        guard keys.contains(key) else { throw Failure.unsupportedYAML }
        return try prepare([key: .bool(value)], url: url, data: data)
    }

    static func prepare(_ patch: [String: ConfigPatchValue], url: URL, data: Data) throws -> NativeRuleEdit {
        guard !patch.isEmpty, var text = String(data: data, encoding: .utf8),
              var expected = try Yams.load(yaml: text) as? [String: Any] else { throw Failure.unsupportedYAML }
        for key in patch.keys.sorted() {
            guard let value = patch[key] else { throw Failure.unsupportedYAML }
            if case let .object(fields) = value {
                guard ["tun", "dns"].contains(key), !fields.isEmpty else { throw Failure.unsupportedYAML }
                var nested = expected[key] as? [String: Any] ?? [:]
                for child in fields.keys.sorted() {
                    guard let item = fields[child] else { throw Failure.unsupportedYAML }
                    let token = try scalar(item, for: "\(key).\(child)")
                    text = try replacing(child, under: key, with: token, in: text)
                    nested[child] = item.jsonValue.foundationObject
                }
                expected[key] = nested
            } else {
                guard keys.contains(key) || portKeys.contains(key) || key == "mode" || key == "log-level"
                else { throw Failure.unsupportedYAML }
                let token = try scalar(value, for: key)
                text = try replacing(key, under: nil, with: token, in: text)
                expected[key] = value.jsonValue.foundationObject
            }
        }
        guard let actual = try Yams.load(yaml: text) as? [String: Any],
              NSDictionary(dictionary: actual).isEqual(to: expected) else { throw Failure.unsupportedYAML }
        return NativeRuleEdit(configURL: url, originalConfig: data, targetURL: url,
                              originalData: data, updatedData: Data(text.utf8), provider: nil)
    }

    private static func scalar(_ value: ConfigPatchValue, for key: String) throws -> String {
        switch value {
        case let .bool(flag) where keys.contains(key) || key == "tun.enable" || key == "dns.ipv6": return flag ? "true" : "false"
        case let .int(port) where portKeys.contains(key) && (0...65535).contains(port): return String(port)
        case let .string(name) where key == "mode" && CoreMode(rawValue: name) != nil: return name
        case let .string(name) where key == "log-level" && ConfigLogLevel(rawValue: name) != nil: return name
        case let .string(name) where key == "tun.stack" && ["mixed", "system", "gvisor", "mips"].contains(name.lowercased()):
            return name
        default: throw Failure.unsupportedYAML
        }
    }

    private static func replacing(_ name: String, under parent: String?, with token: String, in text: String) throws -> String {
        guard let root = try Yams.compose(yaml: text), let top = root.mapping else { throw Failure.unsupportedYAML }
        var mapping = top
        var key = name, replacement = token
        if let parent {
            let sections = top.filter { $0.key.string == parent }
            guard sections.count <= 1 else { throw Failure.unsupportedYAML }
            if let section = sections.first {
                guard let child = section.value.mapping, section.value.anchor == nil,
                      let mark = section.key.mark, let location = child.mark,
                      location.line > mark.line || (location.line == mark.line && location.column > mark.column)
                else { throw Failure.unsupportedYAML }
                mapping = child
            } else {
                key = parent
                replacement = "{\"" + name + "\": " + token + "}"
            }
        }
        let fields = mapping.filter { $0.key.string == key }
        guard fields.count <= 1 else { throw Failure.unsupportedYAML }
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        var lines = text.components(separatedBy: newline)
        // Yams marks count Unicode scalars rather than graphemes or UTF-16 code units.
        func position(_ mark: Mark) throws -> (Int, String.Index) {
            let row = mark.line - 1
            guard lines.indices.contains(row) else { throw Failure.unsupportedYAML }
            let scalars = lines[row].unicodeScalars
            let bom = row == 0 && scalars.first == "\u{FEFF}" ? 1 : 0
            guard let index = scalars.index(scalars.startIndex, offsetBy: mark.column - 1 + bom,
                                            limitedBy: scalars.endIndex) else { throw Failure.unsupportedYAML }
            return (row, index)
        }
        if let field = fields.first {
            guard let keyMark = field.key.mark, let mark = field.value.mark,
                  keyMark.line == mark.line, keyMark.column < mark.column,
                  field.value.anchor == nil, field.value.scalar != nil else { throw Failure.unsupportedYAML }
            let (row, start) = try position(mark)
            let suffix = lines[row][start...]
            // Only simple scalars. Never rewrite an alias, tag, anchored or multiline value.
            guard let original = suffix.range(
                of: #"^(?:[A-Za-z0-9_-]+|"[A-Za-z0-9_-]+"|'[A-Za-z0-9_-]+')(?=$|[\s,}])"#,
                options: [.regularExpression, .anchored]) else { throw Failure.unsupportedYAML }
            lines[row].replaceSubrange(original, with: replacement)
        } else {
            guard let rootMark = mapping.mark else { throw Failure.unsupportedYAML }
            let (firstRow, first) = try position(rootMark)
            // Yams may return .any even for a flow mapping. Inspect the actual opening token.
            if lines[firstRow][first...].hasPrefix("{") {
                let insertion = lines[firstRow].index(after: first)
                let separator = mapping.isEmpty ? "" : ", "
                lines[firstRow].insert(contentsOf: "\"\(key)\": \(replacement)\(separator)", at: insertion)
            } else {
                guard let mark = mapping.first?.key.mark else { throw Failure.unsupportedYAML }
                let (row, start) = try position(mark)
                let indent = String(repeating: " ", count: mark.column - 1)
                lines[row].insert(contentsOf: "\(key): \(replacement)\(newline)\(indent)", at: start)
            }
        }
        return lines.joined(separator: newline)
    }

    static func tunPreferences(in data: Data) -> (enabled: Bool, stack: String?) {
        guard let text = String(data: data, encoding: .utf8),
              let root = try? Yams.compose(yaml: text), let tun = root["tun"] else { return (false, nil) }
        return (tun["enable"]?.bool ?? false, tun["stack"]?.string?.trimmedNonEmpty)
    }

    static func fileSettings(_ dictionary: [String: Any]) -> EditableSettingsSnapshot {
        func port(_ key: String) -> String {
            if let value = dictionary[key] as? Int { return String(value) }
            return dictionary[key] as? String ?? "0"
        }
        return EditableSettingsSnapshot(
            mode: CoreMode(rawValue: (dictionary["mode"] as? String ?? "").lowercased()) ?? .rule,
            allowLan: dictionary["allow-lan"] as? Bool ?? false, ipv6: dictionary["ipv6"] as? Bool ?? true,
            tcpConcurrent: dictionary["tcp-concurrent"] as? Bool ?? false,
            // TUN UI shows actual device state, not a promise of permissions while stopped.
            tunEnabled: false, logLevel: (dictionary["log-level"] as? String)?.lowercased() ?? ConfigLogLevel.info.rawValue,
            port: port("port"), socksPort: port("socks-port"), mixedPort: port("mixed-port"),
            redirPort: port("redir-port"), tproxyPort: port("tproxy-port"))
    }
}
