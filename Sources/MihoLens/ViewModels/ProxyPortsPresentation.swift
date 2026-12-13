enum ProxyPortKind: String, CaseIterable {
    case mixed = "mixed-port"
    case http = "port"
    case socks = "socks-port"
    case redir = "redir-port"
    case tproxy = "tproxy-port"

    var isTransparent: Bool { self == .redir || self == .tproxy }
}

struct ProxyPortsPresentation {
    private enum Listener: Equatable {
        case off, active(Int), invalidDraft

        init(_ rawValue: String) {
            let trimmed = rawValue.trimmed
            switch Int(trimmed) {
            case 0: self = .off
            case let port? where (1...65535).contains(port): self = .active(port)
            default: self = trimmed.isEmpty ? .off : .invalidDraft
            }
        }
    }

    private var listeners: [ProxyPortKind: Listener] = [:]

    init(fields: [SettingsPortField]) {
        for field in fields {
            if let kind = ProxyPortKind(rawValue: field.key) {
                self.listeners[kind] = Listener(field.value)
            }
        }
    }

    static func displayText(_ rawValue: String) -> String {
        rawValue.trimmed == "0" ? "" : rawValue
    }

    static func storedText(_ input: String) -> String {
        input.trimmed.isEmpty ? "0" : input
    }

    var mixedPort: Int? {
        guard case let .active(port) = self.listeners[.mixed] else { return nil }
        return port
    }

    func placeholder(for kind: ProxyPortKind, language: AppLanguage) -> String {
        if let mixedPort, kind == .http || kind == .socks {
            return L10n.t("ui.settings.port.uses", language: language, String(mixedPort))
        }
        return L10n.t("ui.placeholder.port", language: language)
    }

    private func collapses(_ kind: ProxyPortKind, focused: ProxyPortKind?) -> Bool {
        kind != .mixed && kind != focused && (self.listeners[kind] ?? .off) == .off
    }

    func visiblePorts(expanded: Bool, focused: ProxyPortKind?) -> [ProxyPortKind] {
        ProxyPortKind.allCases.filter { expanded || !self.collapses($0, focused: focused) }
    }

    func disclosureSummary(focused: ProxyPortKind?, language: AppLanguage) -> String? {
        let hidden = ProxyPortKind.allCases.filter { self.collapses($0, focused: focused) }
        guard !hidden.isEmpty else { return nil }
        if let mixedPort {
            let key: String? = switch (hidden.contains(.http), hidden.contains(.socks)) {
            case (true, true): "ui.settings.port.both_shared"
            case (true, false): "ui.settings.port.http_shared"
            case (false, true): "ui.settings.port.socks_shared"
            case (false, false): nil
            }
            if let key { return L10n.t(key, language: language, String(mixedPort)) }
        }
        return L10n.t("ui.settings.port.off_count", language: language, hidden.count)
    }
}
