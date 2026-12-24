import Foundation

/// A native mihomo exclusion can contain independent regexes separated by backticks.
struct NativeGroupNodeExclusion {
    private static let marker = "(?#miholens-disabled-node-v1:"
    var manual: String?
    var disabled: Set<String>

    init(_ original: String?) {
        var parts = original?.components(separatedBy: "\u{0060}") ?? []
        self.disabled = []
        // Only interpret a canonical, app-generated suffix. Leave manual patterns as written.
        while let last = parts.last, let name = Self.node(in: last) {
            self.disabled.insert(name)
            parts.removeLast()
        }
        self.manual = parts.isEmpty ? nil : parts.joined(separator: "\u{0060}")
    }

    var nativeValue: String? {
        let parts = (self.manual.flatMap { $0.isEmpty ? nil : $0 }.map { [$0] } ?? [])
            + self.disabled.sorted().map(Self.exactPattern)
        return parts.isEmpty ? nil : parts.joined(separator: "\u{0060}")
    }

    static func canExclude(_ name: String) -> Bool {
        !name.isEmpty && name != "COMPATIBLE"
            && !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    private static func exactPattern(_ name: String) -> String {
        let encoded = Data(name.utf8).base64EncodedString()
        let literal = NSRegularExpression.escapedPattern(for: name)
            .replacingOccurrences(of: "\u{0060}", with: "\\x60")
        return self.marker + encoded + ")\\A(?:" + literal + ")\\z"
    }

    private static func node(in pattern: String) -> String? {
        guard pattern.hasPrefix(self.marker) else { return nil }
        let payload = pattern.dropFirst(self.marker.count)
        guard let end = payload.firstIndex(of: ")"),
              let data = Data(base64Encoded: String(payload[..<end])),
              let name = String(data: data, encoding: .utf8), self.canExclude(name),
              pattern.utf8.elementsEqual(self.exactPattern(name).utf8)
        else { return nil }
        return name
    }
}

struct NativeGroupNodeChange {
    let group: String
    let node: String
    let disabled: Bool

    func validateBefore(_ current: ProxyGroup?) throws {
        guard let current else { throw QuickRuleError.contextChanged }
        guard self.disabled else {
            guard !current.all.contains(self.node) else { throw NativeProxyProviderError.nodeMembershipChanged }
            return
        }
        guard current.all.contains(self.node) else { throw NativeProxyProviderError.nodeMembershipChanged }
        guard current.all.contains(where: { $0 != self.node }) else {
            throw NativeProxyProviderError.nodeLastCandidate
        }
        guard current.now != self.node, current.fixed != self.node, current.now != nil else {
            throw NativeProxyProviderError.nodeCurrentlyInUse
        }
    }

    func verifyCandidates(before: ProxyGroup?, after: ProxyGroup?, emptyFallback: String? = nil) throws {
        guard let before, let after else { throw NativeProxyProviderError.nodeMembershipChanged }
        try self.validateBefore(before)
        if self.disabled {
            guard after.all == before.all.filter({ $0 != self.node }) else {
                throw NativeProxyProviderError.nodeMembershipChanged
            }
        } else {
            // mihomo removes its synthetic fallback as soon as a real candidate returns.
            if before.all == [emptyFallback ?? "COMPATIBLE"], after.all == [self.node] { return }
            // Allow clearing an exclusion after its provider removed the node; never rearrange others.
            guard after.all.filter({ $0 != self.node }) == before.all else {
                throw NativeProxyProviderError.nodeMembershipChanged
            }
        }
    }
}
