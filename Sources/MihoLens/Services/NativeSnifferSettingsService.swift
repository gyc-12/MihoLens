import Foundation
import Yams

enum SniffProtocol: String, CaseIterable, Sendable {
    case http = "HTTP", tls = "TLS", quic = "QUIC"
    var suggestedPorts: [String] { self == .http ? ["80", "8080-8880"] : ["443", "8443"] }
}

struct NativeSnifferSettings: Equatable, Sendable {
    struct ProtocolSettings: Equatable, Sendable {
        var enabled: Bool
        var ports: [String]
    }
    var enable = false
    var forceDNSMapping = true
    var parsePureIP = true
    var overrideDestination = true
    var protocols: [SniffProtocol: ProtocolSettings] = [:]
    var httpOverrideDestination: Bool?
    var skipDomain: [String] = []
    var forceDomain: [String] = []
    static let recommendedSkipDomains = ["Mijia Cloud", "+.push.apple.com"]
}

struct NativeSnifferSnapshot: Equatable, Sendable, Identifiable {
    let configURL: URL
    let data: Data
    let settings: NativeSnifferSettings
    var id: URL { configURL }
}

enum SnifferSettingsError: Error, Equatable { case invalidPort(String, String) }

struct NativeSnifferSettingsService {
    func read(configURL: URL, data: Data? = nil) throws -> NativeSnifferSnapshot {
        let bytes = try data ?? Data(contentsOf: configURL)
        guard let text = String(data: bytes, encoding: .utf8), let root = try Yams.load(yaml: text) as? [String: Any] else {
            throw QuickRuleError.invalidConfig
        }
        return try snapshot(configURL: configURL, bytes: bytes, root: root)
    }

    func snapshot(configURL: URL, bytes: Data, root: [String: Any]) throws -> NativeSnifferSnapshot {
        let section = try mapping(root["sniffer"])
        let sniff = try mapping(section["sniff"])
        let legacy = (section["sniffing"] as? [String] ?? []).map { $0.uppercased() }
        var settings = NativeSnifferSettings()
        settings.enable = section["enable"] as? Bool ?? false
        settings.forceDNSMapping = section["force-dns-mapping"] as? Bool ?? true
        settings.parsePureIP = section["parse-pure-ip"] as? Bool ?? true
        settings.overrideDestination = section["override-destination"] as? Bool ?? true
        settings.skipDomain = section["skip-domain"] as? [String] ?? []
        settings.forceDomain = section["force-domain"] as? [String] ?? []
        for kind in SniffProtocol.allCases {
            let key = sniff.keys.first { $0.uppercased() == kind.rawValue }
            let entry = try mapping(key.flatMap { sniff[$0] })
            let inherited = sniff.isEmpty && legacy.contains(kind.rawValue)
            let raw = (inherited ? section["port-whitelist"] : entry["ports"]) as? [Any]
            let ports = raw?.map { String(describing: $0) } ?? (key != nil || inherited ? [] : kind.suggestedPorts)
            settings.protocols[kind] = .init(enabled: key != nil || inherited, ports: ports)
            if kind == .http { settings.httpOverrideDestination = entry["override-destination"] as? Bool }
        }
        return NativeSnifferSnapshot(configURL: configURL, data: bytes, settings: settings)
    }

    func prepare(_ draft: NativeSnifferSettings, snapshot: NativeSnifferSnapshot) throws -> NativeRuleEdit {
        let text = String(decoding: snapshot.data, as: UTF8.self)
        guard var root = try Yams.load(yaml: text) as? [String: Any] else { throw QuickRuleError.invalidConfig }
        let old = snapshot.settings
        var section = try mapping(root["sniffer"])
        for (key, value, previous) in [("enable", draft.enable, old.enable), ("force-dns-mapping", draft.forceDNSMapping, old.forceDNSMapping),
                                       ("parse-pure-ip", draft.parsePureIP, old.parsePureIP), ("override-destination", draft.overrideDestination, old.overrideDestination)] where value != previous {
            section[key] = value
        }
        if draft.skipDomain != old.skipDomain { section["skip-domain"] = draft.skipDomain }
        if draft.forceDomain != old.forceDomain { section["force-domain"] = draft.forceDomain }
        if draft.protocols != old.protocols || draft.httpOverrideDestination != old.httpOverrideDestination {
            var sniff = try mapping(section["sniff"])
            for kind in SniffProtocol.allCases {
                let key = sniff.keys.first { $0.uppercased() == kind.rawValue } ?? kind.rawValue
                guard let config = draft.protocols[kind], config.enabled else { sniff.removeValue(forKey: key); continue }
                var entry = try mapping(sniff[key])
                for port in config.ports where !Self.validPort(port) { throw SnifferSettingsError.invalidPort(kind.rawValue, port) }
                if config != old.protocols[kind] || sniff[key] == nil { entry["ports"] = config.ports }
                if kind == .http, draft.httpOverrideDestination != old.httpOverrideDestination { entry["override-destination"] = draft.httpOverrideDestination }
                sniff[key] = entry
            }
            section["sniff"] = sniff
            section.removeValue(forKey: "sniffing")
        }
        root["sniffer"] = section
        let updated = draft == old ? snapshot.data : try render(root, section: section, text: text)
        return NativeRuleEdit(configURL: snapshot.configURL, originalConfig: snapshot.data,
                              targetURL: snapshot.configURL.resolvingSymlinksInPath(), originalData: snapshot.data,
                              updatedData: updated, provider: nil)
    }

    static func validPort(_ text: String) -> Bool {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let lo = UInt16(parts[0]), let hi = UInt16(parts[parts.count - 1]) else { return false }
        return lo > 0 && lo <= hi
    }

    private func mapping(_ value: Any?) throws -> [String: Any] {
        if value == nil || value is NSNull { return [:] }
        guard let map = value as? [String: Any] else { throw QuickRuleError.invalidConfig }
        return map
    }

    private func render(_ root: [String: Any], section: [String: Any], text: String) throws -> Data {
        guard let fields = try Yams.compose(yaml: text)?.mapping else { throw QuickRuleError.invalidConfig }
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        var lines = text.components(separatedBy: newline)
        let pairs = Array(fields)
        guard pairs.filter({ $0.key.string == "sniffer" }).count <= 1 else { throw QuickRuleError.invalidConfig }
        var replacement = try Yams.dump(object: ["sniffer": section], allowUnicode: true).trimmingCharacters(in: .newlines).components(separatedBy: "\n")
        if fields.style != .flow {
            if let index = pairs.firstIndex(where: { $0.key.string == "sniffer" }), let mark = pairs[index].key.mark, mark.column == 1 {
                let start = mark.line - 1
                var end = pairs.dropFirst(index + 1).first?.key.mark.map { $0.line - 1 } ?? lines.count
                while end > start + 1 {
                    let tail = lines[end - 1].trimmed
                    guard tail.isEmpty || tail.hasPrefix("#") || tail == "..." else { break }
                    end -= 1
                }
                if lines[start].trimmed.hasPrefix("sniffer:"), let comment = lines[start].dropFirst(8).trimmedNonEmptyComment {
                    replacement[0] += " " + comment
                }
                lines.replaceSubrange(start..<end, with: replacement)
            } else if let mark = pairs.first?.key.mark, mark.column == 1 {
                lines.insert(contentsOf: replacement, at: mark.line - 1)
            }
            let result = lines.joined(separator: newline)
            if let actual = try? Yams.load(yaml: result) as? [String: Any], NSDictionary(dictionary: actual).isEqual(to: root),
               try Yams.compose(yaml: result) != nil { return Data(result.utf8) }
        }
        let result = try Yams.dump(object: root, allowUnicode: true).replacingOccurrences(of: "\n", with: newline)
        guard try Yams.compose(yaml: result)?.mapping != nil else { throw QuickRuleError.invalidConfig }
        return Data(result.utf8)
    }
}

private extension Substring {
    var trimmedNonEmptyComment: String? {
        let remainder = trimmingCharacters(in: .whitespaces)
        return remainder.hasPrefix("#") ? remainder : nil
    }
}
