import Foundation
import Yams

/// Only derived values cross the actor boundary. The parser tree is released after each new version.
struct NativeConfigSnapshot: Sendable {
    let id = UUID()
    let url: URL
    let data: Data
    let rules: Result<NativeRuleDocument, Error>
    let providers: Result<NativeProxyProviderDocument, Error>
    let settings: EditableSettingsSnapshot
    let tunStack: String?
    let dns: NativeDNSSnapshot
    let sniffer: NativeSnifferSnapshot?
    let healthchecks: [String: ProxyHealthcheckSettings]

    init(url: URL, data: Data, service: NativeRuleService) throws {
        guard let text = String(data: data, encoding: .utf8), let root = try Yams.compose(yaml: text),
              let dictionary = root.any as? [String: Any] else { throw QuickRuleError.invalidConfig }
        self.url = url
        self.data = data
        rules = Result { try service.read(configURL: url, data: data, root: root, dictionary: dictionary) }
        providers = Result { try NativeProxyProviderService().read(configURL: url, data: data, root: root) }
        settings = NativeCoreSettingsService.fileSettings(dictionary)
        tunStack = (dictionary["tun"] as? [String: Any])?["stack"] as? String
        dns = NativeDNSSettingsService().snapshot(configURL: url, content: data, root: root)
        sniffer = try? NativeSnifferSettingsService().snapshot(configURL: url, bytes: data, root: dictionary)
        healthchecks = ProxyHealthcheckSettings.read(root: dictionary)
    }
}

actor NativeConfigSnapshotCache {
    private var latest: NativeConfigSnapshot?

    func read(url: URL, service: NativeRuleService) throws -> NativeConfigSnapshot {
        try Task.checkCancellation()
        let data = try Data(contentsOf: url)
        if let latest, latest.url == url, latest.data == data { return latest }
        let snapshot = try NativeConfigSnapshot(url: url, data: data, service: service)
        latest = snapshot
        return snapshot
    }
}
