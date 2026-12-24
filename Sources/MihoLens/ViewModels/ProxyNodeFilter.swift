import Foundation

struct ProxyNodeFilter: Hashable {
    struct Sections {
        var visible: [String] = []
        var folded: [String] = []

        mutating func append(_ name: String, folded: Bool) {
            if folded { self.folded.append(name) } else { self.visible.append(name) }
        }
    }

    struct Result {
        let sections: Sections
        let protocols: [String]
        let selectedProtocol: String?
    }

    var query = ""
    var onlyAvailable = false
    var selectedProtocol: String?

    static func protocolName(_ type: String?) -> String? {
        guard let type = type.trimmedNonEmpty else { return nil }
        switch type.lowercased() {
        case "selector", "select", "urltest", "url-test", "fallback", "loadbalance", "load-balance", "relay": return "Group"
        case "ss", "shadowsocks": return "SS"
        case "ssr", "shadowsocksr": return "SSR"
        case "hysteria2", "hy2": return "Hysteria2"
        case "hysteria": return "Hysteria"
        case "vless": return "VLESS"
        case "vmess": return "VMess"
        case "trojan": return "Trojan"
        case "wireguard": return "WireGuard"
        case "tuic": return "TUIC"
        case "anytls": return "AnyTLS"
        case "socks5": return "Socks5"
        case "http": return "HTTP"
        default: return type
        }
    }

    func evaluate(_ nodes: [String], folded: Set<String>, timedOut: Set<String>,
                  typeForNode: (String) -> String?, delayForNode: (String) -> Int?) -> Result {
        let query = self.query.trimmed
        var protocols: [String] = []
        var seen = Set<String>()
        var all = Sections()
        var selected = Sections()
        var hasPositiveDelay = false
        var typeFacts: [String?: (name: String?, matches: Bool)] = [:]
        for node in nodes {
            let rawType = typeForNode(node)
            let facts: (name: String?, matches: Bool)
            if let cached = typeFacts[rawType] {
                facts = cached
            } else {
                let type = Self.protocolName(rawType)
                let typeMatches = !query.isEmpty && (rawType?.localizedStandardContains(query) == true
                    || type?.localizedStandardContains(query) == true)
                facts = (type, typeMatches)
                typeFacts[rawType] = facts
                if let type, seen.insert(type).inserted { protocols.append(type) }
            }
            if self.onlyAvailable {
                let delay = delayForNode(node)
                if !hasPositiveDelay, let delay, delay > 0 {
                    // Previously collected unknowns cease to qualify, even if this node misses the text or protocol filter.
                    hasPositiveDelay = true
                    all = Sections()
                    selected = Sections()
                }
                if timedOut.contains(node) || (delay.map { $0 <= 0 } ?? hasPositiveDelay) { continue }
            }
            guard query.isEmpty || facts.matches || node.localizedStandardContains(query) else { continue }
            let isFolded = query.isEmpty && folded.contains(node)
            all.append(node, folded: isFolded)
            if let type = facts.name, type == self.selectedProtocol { selected.append(node, folded: isFolded) }
        }
        let selection = self.selectedProtocol.flatMap { protocols.count >= 2 && seen.contains($0) ? $0 : nil }
        return Result(sections: selection == nil ? all : selected, protocols: protocols, selectedProtocol: selection)
    }
}

/// Leaving a row cancels only its own pending expansion. A delayed collapse
/// must survive travel across the gap until the secondary column takes over.
@MainActor
final class SubgroupHoverIntent {
    private var pendingOpen: String?
    private(set) var task: Task<Void, Never>?

    func update(node: String, nested: Bool, hovering: Bool, expanded: String?,
                apply: @escaping @MainActor (String?) -> Void) {
        guard hovering else {
            if pendingOpen == node { cancel() }
            return
        }
        cancel()
        let next = nested ? node : nil
        guard next != expanded else { return }
        pendingOpen = next
        task = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(nested ? 180 : 220)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.pendingOpen = nil
            self.task = nil
            apply(next)
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        pendingOpen = nil
    }
}

enum NestedProxyGroupResolver {
    enum MemberInteraction: Equatable {
        case select
        case inspect
    }

    struct Target: Equatable {
        let group: ProxyGroup
        let memberInteraction: MemberInteraction
    }

    static let maxDepth = 2

    static func resolve(
        named node: String,
        in groups: [ProxyGroup],
        ancestors: Set<String>) -> Target?
    {
        guard ancestors.count < Self.maxDepth, !ancestors.contains(node),
              let group = groups.first(where: { $0.name == node }), !group.all.isEmpty
        else { return nil }
        switch group.type?.lowercased() {
        case "selector": return Target(group: group, memberInteraction: .select)
        case "fallback": return Target(group: group, memberInteraction: .inspect)
        default: return nil
        }
    }
}
