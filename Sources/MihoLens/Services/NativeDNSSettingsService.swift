import Foundation
import Yams

struct NativeDNSSnapshot: Equatable, Sendable {
    let configURL: URL
    let data: Data
    let dnsEnabled: Bool
    let dnsIPv6: Bool
    let enhancedMode: String?
    let fakeIPRange: String?
    let fakeIPRange6: String?
    let tunEnabled: Bool
}

struct NativeDNSSettingsService {
    func read(configURL: URL, data: Data? = nil) throws -> NativeDNSSnapshot {
        let content = try data ?? Data(contentsOf: configURL)
        guard let text = String(data: content, encoding: .utf8),
              let root = try? Yams.compose(yaml: text), root.mapping != nil else {
            throw QuickRuleError.invalidConfig
        }
        return snapshot(configURL: configURL, content: content, root: root)
    }

    func snapshot(configURL: URL, content: Data, root: Node) -> NativeDNSSnapshot {
        let dns = root["dns"]
        let tun = root["tun"]
        return NativeDNSSnapshot(
            configURL: configURL,
            data: content,
            dnsEnabled: flag(dns?["enable"]),
            dnsIPv6: flag(dns?["ipv6"]),
            enhancedMode: dns?["enhanced-mode"]?.string?.trimmedNonEmpty,
            fakeIPRange: dns?["fake-ip-range"]?.string?.trimmedNonEmpty,
            fakeIPRange6: dns?["fake-ip-range6"]?.string?.trimmedNonEmpty,
            tunEnabled: flag(tun?["enable"]))
    }

    func prepareDNSIPv6(_ enabled: Bool, snapshot: NativeDNSSnapshot) throws -> NativeRuleEdit {
        try NativeCoreSettingsService.prepare(["dns": .object(["ipv6": .bool(enabled)])],
                                              url: snapshot.configURL, data: snapshot.data)
    }

    private func flag(_ node: Node?) -> Bool {
        node?.bool ?? ["true", "1", "yes", "on"].contains(node?.string?.lowercased() ?? "")
    }
}
