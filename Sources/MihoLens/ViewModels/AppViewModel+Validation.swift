import Foundation
import Yams

@MainActor
extension AppViewModel {
    private var defaultControllerAddress: String {
        "127.0.0.1:9090"
    }

    func applyExternalControllerFromConfig(_ rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        guard self.isValidExternalController(trimmed) else {
            self.appendExternalControllerWarningOnce(
                key: "invalid:\(trimmed)",
                message: "Ignored invalid external-controller value: \(trimmed)")
            return
        }

        if externalControllerDisplay != trimmed {
            externalControllerDisplay = trimmed
        }
        localExternalControllerDisplay = trimmed

        if let host = controllerHost(from: trimmed), !isLoopbackHost(host) {
            self.appendExternalControllerWarningOnce(
                key: "risk:\(host.lowercased())",
                message: "[security] external-controller host is not loopback: \(host)")
        }

        let clientController = self.normalizedControllerForClientAccess(trimmed)
        let didChangeController = controller != clientController
        if didChangeController {
            controller = clientController
        }
        self.refreshControllerUIURL()
        if didChangeController || apiClient == nil {
            ensureAPIClient()
        }
    }

    private func isValidExternalController(_ value: String) -> Bool {
        guard let components = parsedControllerComponents(from: value),
              let scheme = components.scheme?.lowercased(),
              let host = components.host,
              !host.isEmpty
        else {
            return false
        }
        guard scheme == "http" || scheme == "https" else {
            return false
        }
        if let port = components.port {
            return (1...65535).contains(port)
        }
        return true
    }

    func controllerHost(from value: String) -> String? {
        self.parsedControllerComponents(from: value)?.host
    }

    private func unbracketedHost(_ host: String) -> String {
        var normalized = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.hasPrefix("["), normalized.hasSuffix("]"), normalized.count >= 2 {
            normalized.removeFirst()
            normalized.removeLast()
        }
        return normalized
    }

    private func isLoopbackHost(_ host: String) -> Bool {
        let normalized = self.unbracketedHost(host)
        return normalized == "localhost"
            || normalized == "127.0.0.1"
            || normalized == "::1"
            || normalized == "0:0:0:0:0:0:0:1"
    }

    private func appendExternalControllerWarningOnce(key: String, message: String) {
        if externalControllerWarningKeys.insert(key).inserted {
            appendLog(level: "warning", message: message)
        }
    }

    func normalizedControllerAddress(_ value: String) -> String {
        if value.hasPrefix("http://") || value.hasPrefix("https://") {
            return value
        }
        return "http://\(value)"
    }

    private func parsedControllerComponents(from value: String) -> URLComponents? {
        URLComponents(string: self.normalizedControllerAddress(value))
    }

    @discardableResult
    func applyExternalControllerFromSelectedConfigFile(configPath: String, data: Data? = nil) -> String {
        let bytes = data ?? (try? Data(contentsOf: URL(fileURLWithPath: configPath)))
        let raw = bytes.flatMap { String(data: $0, encoding: .utf8) }
        let values = raw.map(controllerFields) ?? [:]
        let launchController = resolvedController(values["external-controller"])
        applyExternalControllerFromConfig(launchController)
        if raw != nil {
            applyControllerSecretFromConfig(values["secret"])
            applyExternalUIConfiguration(hasURL: values["external-ui-url"].trimmedNonEmpty != nil,
                                         name: values["external-ui-name"])
        }
        return launchController
    }

    private func applyControllerSecretFromConfig(_ rawValue: String?) {
        let normalizedSecret = self.normalizedControllerSecret(rawValue)
        let currentSecret = self.normalizedControllerSecret(controllerSecret)
        if normalizedSecret != currentSecret {
            controllerSecret = normalizedSecret
        }
        self.refreshControllerUIURL()
        ensureAPIClient()
    }

    func applyExternalUIConfiguration(hasURL: Bool, name: String?) {
        self.hasConfiguredExternalUI = hasURL
        self.configuredExternalUIName = hasURL ? self.normalizedExternalUIName(name) : nil
        self.refreshControllerUIURL()
    }

    func refreshControllerUIURL() {
        let nextURL = self.makeControllerUIURL(
            self.controller,
            secret: self.controllerSecret,
            hasConfiguredExternalUI: self.hasConfiguredExternalUI,
            externalUIName: self.configuredExternalUIName)
        if self.controllerUIURL != nextURL {
            self.controllerUIURL = nextURL
        }
    }

    private func controllerFields(_ raw: String) -> [String: String] {
        let sanitized = raw.hasPrefix("\u{FEFF}") ? String(raw.dropFirst()) : raw
        let keys: Set<String> = ["external-controller", "external-ui-name", "external-ui-url", "secret"]
        if let parsed = try? Yams.load(yaml: sanitized) as? [String: Any] {
            var values: [String: String] = [:]
            for key in keys {
                guard let rawValue = parsed[key], !(rawValue is NSNull) else { continue }
                if let string = rawValue as? String {
                    let normalized = key == "secret" ? string : string.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !normalized.isEmpty { values[key] = normalized }
                } else if let bool = rawValue as? Bool {
                    values[key] = bool ? "true" : "false"
                } else if let number = rawValue as? NSNumber {
                    values[key] = number.stringValue
                }
            }
            return values
        }

        var values: [String: String] = [:]
        var topLevelIndent: Int?
        for line in sanitized.split(whereSeparator: \.isNewline) {
            let lineText = String(line)
            let indent = self.leadingWhitespaceCount(in: lineText)
            let content = String(lineText.dropFirst(indent))
            let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedContent.isEmpty || trimmedContent.hasPrefix("#") {
                continue
            }

            if topLevelIndent == nil {
                topLevelIndent = indent
            }
            guard indent == topLevelIndent else {
                continue
            }

            guard let colon = content.firstIndex(of: ":") else { continue }
            let key = content[..<colon].trimmingCharacters(in: .whitespaces)
            guard keys.contains(key) else { continue }
            if let value = extractYAMLScalarValue(key: key, fromYAMLLineContent: content) {
                values[key] = value
            } else {
                values.removeValue(forKey: key)
            }
        }
        return values
    }

    private func extractYAMLScalarValue(key: String, fromYAMLLineContent line: String) -> String? {
        let escapedKey = NSRegularExpression.escapedPattern(for: key)
        let linePattern = #"^\#(escapedKey)\s*:\s*(.*)$"#
        guard let range = line.range(
            of: linePattern,
            options: [.regularExpression])
        else {
            return nil
        }

        let prefixPattern = #"^\#(escapedKey)\s*:\s*"#
        var value = String(line[range]).replacingOccurrences(
            of: prefixPattern,
            with: "",
            options: [.regularExpression])

        value = self.stripYAMLInlineComment(value).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }

        let wasQuoted = value.count >= 2
            && ((value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")))
        if wasQuoted {
            if let decoded = try? Yams.load(yaml: value) as? String {
                value = decoded
            } else {
                value.removeFirst()
                value.removeLast()
            }
            if key != "secret" {
                value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return value.isEmpty ? nil : value
        }

        guard !value.isEmpty else { return nil }
        if value == "~" || value.lowercased() == "null" {
            return nil
        }
        return value
    }

    private func normalizedControllerSecret(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private func normalizedExternalUIName(_ value: String?) -> String? {
        guard var trimmed = value?.trimmedNonEmpty else { return nil }

        while trimmed.hasPrefix("/") {
            trimmed.removeFirst()
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }

        return trimmed.trimmedNonEmpty
    }

    private func leadingWhitespaceCount(in line: String) -> Int {
        line.prefix { $0 == " " || $0 == "\t" }.count
    }

    private func stripYAMLInlineComment(_ value: String) -> String {
        var inSingleQuote = false
        var inDoubleQuote = false
        var isEscaped = false
        var result = ""

        for char in value {
            if isEscaped {
                result.append(char)
                isEscaped = false
                continue
            }

            if char == "\\", inDoubleQuote {
                result.append(char)
                isEscaped = true
                continue
            }

            if char == "'", !inDoubleQuote {
                inSingleQuote.toggle()
                result.append(char)
                continue
            }

            if char == "\"", !inSingleQuote {
                inDoubleQuote.toggle()
                result.append(char)
                continue
            }

            if char == "#", !inSingleQuote, !inDoubleQuote {
                break
            }

            result.append(char)
        }

        return result
    }

    private func resolvedController(_ parsed: String?) -> String {
        if let parsed {
            guard self.isValidExternalController(parsed) else {
                self.appendExternalControllerWarningOnce(
                    key: "invalid:\(parsed)",
                    message: "Ignored invalid external-controller value: \(parsed)")
                return self.defaultControllerAddress
            }
            if parsed.hasPrefix("http://") || parsed.hasPrefix("https://"),
               let components = self.parsedControllerComponents(from: parsed),
               let hostPort = self.hostPortString(from: components)
            {
                return hostPort
            }
            return parsed
        }
        return self.defaultControllerAddress
    }

    private func normalizedControllerForClientAccess(_ value: String) -> String {
        guard let components = parsedControllerComponents(from: value),
              let host = components.host
        else {
            return value
        }

        let normalizedHost = self.unbracketedHost(host)
        let replacementHost: String
        switch normalizedHost {
        case "0.0.0.0":
            replacementHost = "127.0.0.1"
        case "::", "0:0:0:0:0:0:0:0":
            replacementHost = "::1"
        default:
            return value
        }

        let hostPort = self.formatHostPort(host: replacementHost, port: components.port)
        if let scheme = components.scheme?.lowercased(), value.hasPrefix("http://") || value.hasPrefix("https://") {
            let path = components.percentEncodedPath
            let query = components.percentEncodedQuery.map { "?\($0)" } ?? ""
            return "\(scheme)://\(hostPort)\(path)\(query)"
        }
        return hostPort
    }

    private func hostPortString(from components: URLComponents) -> String? {
        guard let host = components.host, !host.isEmpty else {
            return nil
        }
        return self.formatHostPort(host: self.unbracketedHost(host), port: components.port)
    }

    private func formatHostPort(host: String, port: Int?) -> String {
        let hostSegment = host.contains(":") ? "[\(host)]" : host
        if let port {
            return "\(hostSegment):\(port)"
        }
        return hostSegment
    }
}
