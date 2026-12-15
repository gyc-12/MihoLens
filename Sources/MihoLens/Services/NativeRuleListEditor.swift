import Foundation
import Yams

/// Positions refer to the original list, not the current sort order or the text of a rule.
enum RuleListChange: Equatable {
    case insert(at: Int, value: String)
    case replace(at: Int, value: String)
    case remove(at: Int)

    var index: Int {
        switch self {
        case let .insert(i, _), let .replace(i, _), let .remove(i): i
        }
    }

    var value: String? {
        switch self {
        case let .insert(_, value), let .replace(_, value): value
        case .remove: nil
        }
    }

    func applying(to before: [String]) throws -> [String] {
        if let value {
            guard !value.trimmed.isEmpty, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  !value.contains(where: \.isNewline)
            else { throw QuickRuleError.invalidRuleText }
        }
        var result = before
        switch self {
        case let .insert(index, value):
            guard (0...before.count).contains(index) else { throw QuickRuleError.contextChanged }
            result.insert(value, at: index)
        case let .replace(index, value):
            guard before.indices.contains(index) else { throw QuickRuleError.contextChanged }
            result[index] = value
        case let .remove(index):
            guard before.indices.contains(index) else { throw QuickRuleError.contextChanged }
            result.remove(at: index)
        }
        return result
    }
}

/// Make a single, source-local change. Never re-serialize an entire profile or rule provider.
/// The parsed candidate must differ at exactly one list path. Anchors, inherited mappings
/// and unsupported layouts fail closed if that cannot be established.
enum NativeRuleListEditor {
    enum Failure: Error { case unsafeLayout }

    static func yaml(_ data: Data, path: [String], values: [String], change: RuleListChange,
                     custom: Bool? = nil) throws -> Data {
        let updated = try change.applying(to: values)
        guard let text = String(data: data, encoding: .utf8), let root = try Yams.compose(yaml: text),
              let dictionary = root.any as? [String: Any], let key = path.last else { throw Failure.unsafeLayout }
        let expected = try replacing(in: dictionary, path: path[...], original: values, updated: updated)
        var parent = root
        for segment in path.dropLast() {
            guard let map = parent.mapping, map.filter({ $0.key.string == segment }).count == 1,
                  let next = parent[segment] else { throw Failure.unsafeLayout }
            parent = next
        }
        guard let map = parent.mapping, map.filter({ $0.key.string == key }).count <= 1 else {
            throw Failure.unsafeLayout
        }
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        var lines = text.components(separatedBy: newline)
        guard !lines.contains(where: { $0.contains(where: \.isNewline) }) else { throw Failure.unsafeLayout }
        let field = map.first(where: { $0.key.string == key })
        let sequence = field?.value.sequence
        let rendered = change.value.map { "'" + $0.replacingOccurrences(of: "'", with: "''") + "'" } ?? ""
        let inserted = rendered + marker(custom, comment: "")
        if values.isEmpty {
            // Empty flow lists in a flow mapping cannot be rewritten as block mappings.
            if let field, let keyMark = field.key.mark, let mark = field.value.mark {
                guard keyMark.line == mark.line, lines.indices.contains(mark.line - 1), mark.column > 0
                else { throw Failure.unsafeLayout }
                let row = mark.line - 1
                let line = lines[row]
                let prefix = String(line.unicodeScalars.prefix(mark.column - 1))
                let suffix = String(line.unicodeScalars.dropFirst(mark.column - 1))
                if suffix.hasPrefix("[") && (prefix.contains("{") || custom != true) {
                    guard suffix.first == "[", let close = suffix.firstIndex(of: "]") else { throw Failure.unsafeLayout }
                    lines[row] = prefix + "[" + inserted + (custom == true ? newline + "  " : "") + suffix[close...]
                } else {
                    let comment = NativeRuleService.comment(in: suffix, style: .plain)
                    guard prefix.trimmed.hasSuffix(":") else { throw Failure.unsafeLayout }
                    let indent = String(repeating: " ", count: keyMark.column + 1)
                    lines[row] = prefix.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
                        + (comment.isEmpty ? "" : " " + comment)
                    lines.insert(indent + "- " + inserted, at: row + 1)
                }
            } else {
                guard field == nil, path == ["rules"], map.style != .flow else { throw Failure.unsafeLayout }
                let end = lines.firstIndex { $0.trimmed == "..." } ?? (lines.count - (lines.last == "" ? 1 : 0))
                lines.insert(contentsOf: ["rules:", "  - " + inserted], at: end)
            }
        } else {
            let i = min(change.index, values.count - 1)
            guard let field, let sequence, sequence.count == values.count, let keyMark = field.key.mark,
                  let scalar = sequence[i].scalar, let mark = sequence[i].mark, mark.line >= keyMark.line,
                  mark.column > 0, lines.indices.contains(mark.line - 1),
                  mark.column - 1 <= lines[mark.line - 1].unicodeScalars.count
            else { throw Failure.unsafeLayout }
            let row = mark.line - 1
            let prefix = String(lines[row].unicodeScalars.prefix(mark.column - 1))
            let tail = String(lines[row].unicodeScalars.dropFirst(mark.column - 1))
            // Yams can return .any for both flow and block collections. Use the scalar's source prefix.
            if prefix.trimmed != "-" {
                try editFlow(lines: &lines, row: row, prefix: prefix, tail: tail, value: values[i],
                             rendered: rendered, custom: custom, count: values.count, change: change, newline: newline)
            } else {
                var end = row + 1
                if scalar.style == .folded || scalar.style == .literal {
                    let indent = prefix.prefix(while: \.isWhitespace).count
                    while end < lines.count, !lines[end].trimmed.isEmpty, !lines[end].trimmed.hasPrefix("#"),
                          lines[end].prefix(while: \.isWhitespace).count > indent { end += 1 }
                }
                switch change {
                case .insert:
                    lines.insert(prefix + inserted, at: change.index < values.count ? row : end)
                case .replace:
                    let comment = NativeRuleService.comment(in: tail, style: scalar.style)
                    lines.replaceSubrange(row..<end, with: [prefix + rendered + marker(custom, comment: comment)])
                case .remove:
                    if values.count == 1 {
                        guard keyMark.line > 0, keyMark.line < mark.line,
                              let colon = lines[keyMark.line - 1].firstIndex(of: ":") else { throw Failure.unsafeLayout }
                        let insertion = lines[keyMark.line - 1].index(after: colon)
                        lines[keyMark.line - 1].insert(contentsOf: " []", at: insertion)
                    }
                    lines.removeSubrange(row..<end)
                }
            }
        }
        let candidate = lines.joined(separator: newline)
        guard let actual = try? Yams.load(yaml: candidate) as? [String: Any],
              NSDictionary(dictionary: actual).isEqual(to: expected) else { throw Failure.unsafeLayout }
        return Data(candidate.utf8)
    }

    private static func replacing(in dictionary: [String: Any], path: ArraySlice<String>, original: [String],
                                  updated: [String]) throws -> [String: Any] {
        guard let key = path.first else { throw Failure.unsafeLayout }
        var result = dictionary
        if path.count == 1 {
            let value = result[key]
            guard value as? [String] == original || (original.isEmpty && (value == nil || value is NSNull))
            else { throw QuickRuleError.contextChanged }
            result[key] = updated
        } else {
            guard let child = result[key] as? [String: Any] else { throw Failure.unsafeLayout }
            result[key] = try replacing(in: child, path: path.dropFirst(), original: original, updated: updated)
        }
        return result
    }

    private static func marker(_ custom: Bool?, comment: String) -> String {
        var comment = comment
        if let custom {
            let token = NativeRuleService.customMarker
            let hadMarker = comment.components(separatedBy: .whitespaces).contains(token)
            if custom && !hadMarker { comment += comment.isEmpty ? "# " + token : " " + token }
            if !custom && hadMarker {
                comment = comment.replacingOccurrences(of: #"(?<!\S)miholens:custom(?!\S)"#, with: "",
                                                       options: .regularExpression).trimmed
                if comment == "#" { comment = "" }
            }
        }
        return comment.isEmpty ? "" : " " + comment
    }

    /// Keep the other tokens on the line, including their quoting. Only the last scalar on
    /// a physical line can own its trailing comment.
    private static func editFlow(lines: inout [String], row: Int, prefix: String, tail: String, value: String,
                                 rendered: String, custom: Bool?, count: Int, change: RuleListChange,
                                 newline: String) throws {
        var end = tail.startIndex
        var quoted: Character?
        while end < tail.endIndex {
            let c = tail[end]
            if let quote = quoted {
                if quote == "\"", c == "\\" {
                    end = tail.index(after: end)
                    guard end < tail.endIndex else { throw Failure.unsafeLayout }
                } else if quote == c { quoted = nil }
            } else if c == "'" || c == "\"" {
                quoted = c
            } else if c == "," || c == "]" || (c == "#" && end != tail.startIndex && tail[tail.index(before: end)].isWhitespace) {
                break
            }
            end = tail.index(after: end)
        }
        let token = String(tail[..<end]).trimmed
        guard (try? Yams.load(yaml: "value: " + token) as? [String: String])?["value"] == value else {
            throw Failure.unsafeLayout
        }
        let rest = String(tail[end...])
        let separator = rest.first == "," ? "," : (rest.first == "]" ? "]" : "")
        let suffix = String(rest.dropFirst(separator.count))
        let comment = suffix.trimmed.hasPrefix("#") ? suffix.trimmed : ""
        let sharesLine = separator == "," && !suffix.trimmed.isEmpty && comment.isEmpty
        let more = newline + String(repeating: " ", count: max(2, prefix.prefix(while: \.isWhitespace).count))
        switch change {
        case .insert where change.index < count:
            lines[row] = prefix + rendered + "," + (custom == true ? marker(true, comment: "") + more : " ") + tail
        case .insert:
            guard separator == "]" else { throw Failure.unsafeLayout }
            if comment.isEmpty {
                lines[row] = prefix + token + ", " + rendered + rest + marker(custom, comment: "")
            } else {
                lines[row] = prefix + token + ", " + comment + more + rendered + "]" + marker(custom, comment: "")
            }
        case .replace:
            if sharesLine, custom == true {
                lines[row] = prefix + rendered + "," + marker(true, comment: "") + more + suffix
            } else if !comment.isEmpty {
                lines[row] = prefix + rendered + separator + marker(custom, comment: comment)
            } else {
                lines[row] = prefix + rendered + rest + marker(custom, comment: "")
            }
        case .remove:
            if sharesLine {
                lines[row] = prefix + suffix.drop(while: \.isWhitespace)
            } else if separator == "]" {
                let head: String
                if prefix.trimmed.hasSuffix(","), let comma = prefix.lastIndex(of: ",") { head = String(prefix[..<comma]) }
                else { head = prefix }
                lines[row] = head + "]" + (comment.isEmpty ? suffix : "")
            } else if prefix.trimmed.isEmpty {
                lines.remove(at: row)
            } else {
                lines[row] = prefix
            }
        }
    }
}
